#if DEBUG
import CoreModels
import SwiftUI

public struct UpcomingPeriod {
    package let month: Bool
    let interval: DateInterval
    public let days: [Date]
    public let leading: Int
    public let previous: Date?
    public let next: Date?

    public init(selected: Date, month: Bool, interval: DateInterval, calendar: Calendar) {
        self.month = month
        self.interval = interval
        let component: Calendar.Component = month ? .month : .weekOfYear
        let period = calendar.dateInterval(of: component, for: selected)!
        let start = period.start
        leading = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let count = calendar.dateComponents([.day], from: start, to: period.end).day!
        days = (0..<count).map { calendar.date(byAdding: .day, value: $0, to: start)! }
        let last = calendar.date(byAdding: .day, value: -1, to: interval.end)!
        previous = start > interval.start
            ? max(interval.start, calendar.date(byAdding: component, value: -1, to: selected)!) : nil
        next = period.end < interval.end
            ? min(last, calendar.date(byAdding: component, value: 1, to: selected)!) : nil
    }
}

package enum UpcomingCalendarSpacing {
    #if os(tvOS)
    static let column: CGFloat = 28
    static let control: CGFloat = 12
    #elseif os(macOS)
    static let column: CGFloat = 16
    static let control: CGFloat = 6
    #else
    static let column: CGFloat = 16
    static let control: CGFloat = 8
    #endif
    package static let detail = column * 2
}

#if os(tvOS)
private struct UpcomingMonthChange: ViewModifier {
    let month: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entryOffset: CGFloat = 0

    func body(content: Content) -> some View {
        // Animate the new month in place so two sets of dates never overlap.
        content
            .onChange(of: month) { previous, current in
                entryOffset = current < previous ? -48 : 48
            }
            .keyframeAnimator(initialValue: 0.0, trigger: month) { view, remaining in
                view
                    .offset(y: reduceMotion ? 0 : entryOffset * remaining)
                    .opacity(reduceMotion ? 1 : 1 - remaining)
            } keyframes: { _ in
                MoveKeyframe(1)
                CubicKeyframe(0, duration: 0.24, startVelocity: -7, endVelocity: 0)
            }
    }
}
#endif

package struct UpcomingPeriodHeader: View {
    let period: UpcomingPeriod
    @Binding var selected: Date
    @Environment(\.calendar) private var calendar
    #if os(tvOS)
    // tvOS sizes the circular control from the width of its label.
    @ScaledMetric(relativeTo: .body) private var arrowLabelWidth: CGFloat = 36
    @FocusState private var todayFocused: Bool
    #endif

    package init(period: UpcomingPeriod, selected: Binding<Date>) {
        self.period = period
        self._selected = selected
    }

    package var body: some View {
        HStack(spacing: UpcomingCalendarSpacing.control) {
            Group {
                if period.month {
                    Text(period.days[0], format: .dateTime.month(.wide).year())
                        #if os(tvOS)
                        .modifier(UpcomingMonthChange(month: period.days[0]))
                        #endif
                } else {
                    #if os(tvOS)
                    Text(period.days[0]..<period.days[6], format: .interval.month(.wide).day().year())
                    #else
                    Text(period.days[0]..<period.days[6], format: .interval.month(.abbreviated).day().year())
                    #endif
                }
            }
            .font(.title3.bold())
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            arrow(period.previous, forward: false)
            Button("Today") { selected = calendar.startOfDay(for: .now) }
                #if os(tvOS)
                .focused($todayFocused)
                #endif
            arrow(period.next, forward: true)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func arrow(_ target: Date?, forward: Bool) -> some View {
        Button {
            guard let target else { return }
            selected = target
            #if os(tvOS)
            // tvOS otherwise leaves the highlight on a disabled arrow at the feed boundary.
            let month = calendar.dateInterval(of: .month, for: target)!
            if forward ? month.end >= period.interval.end : month.start <= period.interval.start {
                todayFocused = true
            }
            #endif
        } label: {
            Image(systemName: forward ? "chevron.forward" : "chevron.backward")
                #if os(tvOS)
                .frame(minWidth: arrowLabelWidth)
                #elseif os(iOS)
                .frame(minWidth: 24, minHeight: 28)
                #endif
        }
        #if os(tvOS)
        .buttonBorderShape(.circle)
        #endif
        .accessibilityLabel(forward ? Text("Next") : Text("Previous"))
        .disabled(target == nil)
    }
}

package struct UpcomingCalendarPrototype<Artwork: View, Hero: View, Card: View, Status: View>: View {
    let period: UpcomingPeriod
    let releases: [UpcomingRelease]
    @Binding var selected: Date
    let navigate: (MediaItem) -> Void
    let hide: (UpcomingRelease) -> Void
    let droppedShows: DroppedShowsModel?
    let canChange: @MainActor () -> Bool
    let artwork: (UpcomingRelease) -> Artwork
    let hero: (UpcomingRelease, CGSize) -> Hero
    let card: (UpcomingRelease, CGFloat) -> Card
    let entryMarker: () -> AnyView
    let filters: () -> AnyView
    let status: () -> Status
    let posterFraction: CGFloat

    package init(
        period: UpcomingPeriod, releases: [UpcomingRelease], selected: Binding<Date>,
        posterFraction: CGFloat = 1,
        navigate: @escaping (MediaItem) -> Void, hide: @escaping (UpcomingRelease) -> Void,
        droppedShows: DroppedShowsModel? = nil, canChange: @escaping @MainActor () -> Bool = { true },
        @ViewBuilder artwork: @escaping (UpcomingRelease) -> Artwork,
        @ViewBuilder hero: @escaping (UpcomingRelease, CGSize) -> Hero,
        @ViewBuilder card: @escaping (UpcomingRelease, CGFloat) -> Card,
        entryMarker: @escaping () -> AnyView = { AnyView(EmptyView()) },
        filters: @escaping () -> AnyView = { AnyView(EmptyView()) },
        @ViewBuilder status: @escaping () -> Status
    ) {
        self.period = period
        self.releases = releases
        self._selected = selected
        self.navigate = navigate
        self.hide = hide
        self.droppedShows = droppedShows
        self.canChange = canChange
        self.artwork = artwork
        self.hero = hero
        self.card = card
        self.entryMarker = entryMarker
        self.filters = filters
        self.status = status
        self.posterFraction = posterFraction
    }

    @Environment(\.calendar) private var calendar
    @Environment(\.themePalette) private var palette
    @Environment(\.layoutDirection) private var direction
    #if os(tvOS)
    @State private var hasEnteredGrid = false
    @FocusState private var focusedDay: Date?
    @FocusState private var focusedRelease: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let wide = true
    private let gap: CGFloat = 16
    #elseif os(macOS)
    private let wide = true
    private let gap: CGFloat = 8
    #else
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var wide: Bool { sizeClass == .regular }
    private let gap: CGFloat = 5
    #endif
    @State private var weekWidth: CGFloat = 0
    @ScaledMetric(relativeTo: .subheadline) private var textScale: CGFloat = 1
    #if os(tvOS)
    private let dayInset: CGFloat = 8
    private var dayCircle: CGFloat { 46 * textScale }
    #else
    private var dayInset: CGFloat { wide ? 6 : 3 }
    private var dayCircle: CGFloat { (wide ? 30 : 24) * textScale }
    #endif
    /// Concentric with the circle around today's number.
    private var tileRadius: CGFloat { dayCircle / 2 + dayInset }

    package var body: some View {
        let groups = Dictionary(grouping: releases) { calendar.startOfDay(for: $0.date) }
        #if os(tvOS)
        GeometryReader { geometry in
            let gutter = max(UpcomingCalendarSpacing.detail, geometry.safeAreaInsets.trailing)
            HStack(alignment: .top, spacing: gutter) {
                VStack(spacing: 24) {
                    UpcomingPeriodHeader(period: period, selected: $selected)
                    grid(groups: groups)
                }
                .frame(maxWidth: .infinity)
                agenda(groups)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .focusSection()
            }
        }
        #else
        Group {
            if period.month && wide {
                HStack(alignment: .top, spacing: UpcomingCalendarSpacing.detail) {
                    VStack(spacing: gap) {
                        UpcomingPeriodHeader(period: period, selected: $selected)
                        grid(groups: groups)
                    }
                    ScrollView { detail(groups).padding(.horizontal, 12) }
                        .id(selected)
                        .containerRelativeFrame(.horizontal) { width, _ in width * 0.32 }
                }
            } else {
                VStack(spacing: gap) {
                    UpcomingPeriodHeader(period: period, selected: $selected)
                    if !period.month && releases.isEmpty {
                        status().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if period.month {
                        ScrollView {
                            grid(groups: groups)
                            detail(groups).padding(.top)
                        }
                    } else if wide {
                        ScrollView { weekColumns(groups: groups) }
                    } else {
                        weekList(groups: groups)
                    }
                }
            }
        }
        #if os(iOS)
        .padding(.horizontal)
        .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { value in
            let delta = value.translation
            guard abs(delta.width) > 1.5 * abs(delta.height) else { return }
            let forward = (delta.width < 0) == (direction == .leftToRight)
            if let target = forward ? period.next : period.previous { selected = target }
        })
        #elseif os(macOS)
        .focusable()
        .onMoveCommand { movement in
            let offset: Int
            switch movement {
            case .up: offset = -7
            case .down: offset = 7
            case .left: offset = direction == .leftToRight ? -1 : 1
            case .right: offset = direction == .leftToRight ? 1 : -1
            default: return
            }
            if let date = calendar.date(byAdding: .day, value: offset, to: selected),
               date >= period.interval.start, date < period.interval.end { selected = date }
        }
        #endif
        #endif
    }

    #if !os(tvOS)
    private func weekColumns(groups: [Date: [UpcomingRelease]]) -> some View {
        let columnGap = UpcomingCalendarSpacing.column
        let width = max(0, (weekWidth - 6 * columnGap) / 7)
        return HStack(alignment: .top, spacing: columnGap) {
            ForEach(period.days, id: \.self) { day in
                VStack(spacing: columnGap) {
                    VStack(spacing: 4) {
                        Text(day, format: .dateTime.weekday(.abbreviated))
                            .font(.caption).foregroundStyle(palette.secondaryText)
                        dayNumber(day)
                    }
                    .opacity(day < calendar.startOfDay(for: .now) ? 0.5 : 1)
                    if let items = groups[day], width > 0 {
                        ForEach(items) { release in
                            card(release, width)
                                .contextMenu { releaseMenu(release) }
                        }
                    } else {
                        RoundedRectangle(cornerRadius: tileRadius)
                            .fill(palette.fillSubtle).opacity(0.5)
                            .aspectRatio(2 / 3, contentMode: .fit)
                            .padding(.horizontal, width * (1 - posterFraction) / 2)
                            .accessibilityLabel("Nothing airs")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { weekWidth = $0.rounded(.down) }
    }

    private func weekList(groups: [Date: [UpcomingRelease]]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(period.days, id: \.self) { day in
                    HStack(alignment: .top, spacing: 16) {
                        VStack {
                            Text(day, format: .dateTime.weekday(.abbreviated)).font(.caption)
                            dayNumber(day)
                        }
                        .frame(minWidth: 48)
                        dayReleases(groups[day] ?? [], day: day)
                    }
                    .padding(.vertical, 6)
                    Divider()
                }
            }
            .padding(.horizontal, gap)
            .id(period.days.first)
        }
    }

    #endif

    private func grid(groups: [Date: [UpcomingRelease]]) -> some View {
        let rows = (period.leading + period.days.count + 6) / 7
        let start = calendar.dateInterval(of: .weekOfYear, for: period.days[0])!.start
        let weekdays = (0..<7).map { calendar.date(byAdding: .day, value: $0, to: start)! }
        return VStack(spacing: gap) {
            HStack(spacing: gap) {
                ForEach(weekdays, id: \.self) { day in
                    Text(day, format: .dateTime.weekday(.abbreviated))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
                }
            }
            GeometryReader { proxy in
                let height = max(44, (proxy.size.height - CGFloat(rows - 1) * gap) / CGFloat(rows))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: 7), spacing: gap) {
                    ForEach(0..<period.leading, id: \.self) { _ in Color.clear.frame(height: height) }
                    ForEach(period.days, id: \.self) { day in
                        cell(day, items: groups[day] ?? [], height: height)
                    }
                }
                #if os(tvOS)
                .modifier(UpcomingMonthChange(month: period.days[0]))
                #endif
            }
            #if os(tvOS)
            .focusSection()
            .defaultFocus($focusedDay, selected, priority: .userInitiated)
            .onChange(of: focusedDay) { _, day in
                guard let day else { return }
                hasEnteredGrid = true
                selected = day
            }
            #else
            .frame(minHeight: CGFloat(rows) * 44 + CGFloat(rows - 1) * gap,
                   idealHeight: CGFloat(rows) * 60, maxHeight: wide ? .infinity : CGFloat(rows) * 60)
            #endif
        }
    }

    private func cell(_ day: Date, items: [UpcomingRelease], height: CGFloat) -> some View {
        let chosen = calendar.isDate(day, inSameDayAs: selected)
        let shape = RoundedRectangle(cornerRadius: tileRadius)
        let unavailable = day < period.interval.start || day >= period.interval.end
        #if os(tvOS)
        let focused = focusedDay == day
        let fill = palette.fillSubtle.opacity(unavailable ? 0 : 0.5)
        #else
        let fill = palette.fillSubtle
        #endif
        return Button {
            selected = day
            #if os(tvOS)
            if let target = releases.first(where: { $0.date >= day }) {
                focusedRelease = target.id
            }
            #endif
        } label: {
            ZStack {
                #if !os(tvOS)
                shape.fill(palette.backgroundBase)
                #endif
                Group {
                    shape.fill(chosen ? palette.fill : fill)
                    VStack(spacing: dotSize) {
                        dayNumber(day)
                        releaseDots(items.count)
                    }
                    .padding(.vertical, dayInset)
                }
                .opacity(day < calendar.startOfDay(for: .now) && !chosen ? 0.4 : 1)
            }
            .frame(height: height)
            .clipShape(shape)
            #if !os(tvOS)
            .overlay { if chosen { shape.strokeBorder(palette.primaryText, lineWidth: wide ? 3 : 2) } }
            #endif
            .contentShape(shape)
            #if os(tvOS)
            .hoverEffect(.highlight)
            #endif
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        .buttonBorderShape(.roundedRectangle(radius: tileRadius))
        .focused($focusedDay, equals: day)
        // Rail entry and the return from a release must land on the highlighted date.
        .disabled((!hasEnteredGrid || focusedRelease != nil) && !chosen)
        // The system enlarges tiles this small by about 27%; this keeps the lift inside the gaps.
        .scaleEffect(focused ? 0.87 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: focused)
        .zIndex(focused ? 1 : 0)
        #else
        .buttonStyle(.plain)
        #endif
        .disabled(unavailable)
        .background { if chosen { entryMarker() } }
        .accessibilityLabel(Text(day, format: .dateTime.weekday().month().day()))
        .accessibilityValue(Text("^[\(items.count) release](inflect: true)"))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    #if os(tvOS)
    private var dotSize: CGFloat { 8 * textScale }
    #else
    private var dotSize: CGFloat { (wide ? 6 : 4.5) * textScale }
    #endif

    /// One dot per release, as many as fit up to five, under the date. A numeral
    /// here would read as another date. Days without releases keep the row so
    /// numbers line up.
    private func releaseDots(_ count: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach([5, 4, 3, 2], id: \.self) { limit in
                HStack(spacing: dotSize * 0.6) {
                    ForEach(0..<min(count, limit), id: \.self) { _ in
                        Circle().frame(width: dotSize, height: dotSize)
                    }
                }
            }
        }
        .foregroundStyle(palette.secondaryText)
        .frame(height: dotSize)
        .accessibilityHidden(true)
    }

    private func dayNumber(_ day: Date) -> some View {
        let today = calendar.isDateInToday(day)
        return Text(day, format: .dateTime.day())
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(today ? palette.onAccent : palette.primaryText)
            .frame(width: dayCircle, height: dayCircle)
            .background { if today { Circle().fill(palette.accent) } }
    }

    #if os(tvOS)
    private func agenda(_ groups: [Date: [UpcomingRelease]]) -> some View {
        let days = Set(groups.keys).union([selected]).sorted()
        let first = releases.first { $0.date >= selected }?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: gap) {
                    ForEach(Array(days.enumerated()), id: \.element) { index, day in
                        let items = groups[day] ?? []
                        let week = calendar.dateInterval(of: .weekOfYear, for: day)!
                        let startsWeek = index == 0 || days[index - 1] < week.start
                        if startsWeek {
                            HStack(spacing: gap) {
                                UpcomingWeekHeading(week: week)
                                Spacer(minLength: 0)
                                if index == 0 { filters() }
                            }
                            .padding(.top, index == 0 ? 0 : 32)
                            .padding(.bottom, 24)
                            .focusSection()
                        }
                        if items.isEmpty, !releases.isEmpty {
                            HStack(spacing: gap) {
                                Text(day, format: .dateTime.weekday().month().day())
                                Text("Nothing airs").foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                            .id(day)
                        }
                        ForEach(items) { release in
                            let startsDay = release.id == items.first?.id
                            HStack(spacing: 52) {
                                VStack(spacing: 0) {
                                    Text(day, format: .dateTime.weekday(.abbreviated))
                                        .font(.caption).foregroundStyle(.secondary)
                                    dayNumber(day)
                                }
                                .frame(width: dayCircle * 1.25)
                                .opacity(startsDay ? 1 : 0)
                                .accessibilityHidden(true)

                                Button { navigate(release.item) } label: {
                                    HStack(spacing: 24) {
                                        artwork(release).frame(width: 80 * textScale, height: 120 * textScale)
                                        caption(release)
                                        Spacer(minLength: 0)
                                    }
                                    .foregroundStyle(focusedDay == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(palette.primaryText))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .buttonBorderShape(.roundedRectangle(radius: 16))
                                .focused($focusedRelease, equals: release.id)
                                .disabled(focusedDay != nil && release.id != first)
                                .accessibilityLabel(Text(verbatim: release.item.title))
                                .accessibilityValue(Text("\(day, format: .dateTime.weekday().month().day()) \(Text(release.cardCue))"))
                                .contextMenu { releaseMenu(release) }
                            }
                            .padding(.top, startsDay ? (startsWeek ? 0 : 32) : 20)
                            .id(release.id)
                        }
                    }
                    status()
                }
                .padding(.horizontal, gap)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .accessibilityIdentifier("upcoming.month.releases")
            .onChange(of: selected) { _, day in
                guard focusedRelease == nil else { return }
                if let target = groups[day]?.first {
                    proxy.scrollTo(target.id)
                } else {
                    proxy.scrollTo(day)
                }
            }
            .onChange(of: focusedRelease) { _, id in
                if let release = releases.first(where: { $0.id == id }) {
                    selected = calendar.startOfDay(for: release.date)
                }
            }
        }
    }
    #else
    private func detail(_ groups: [Date: [UpcomingRelease]]) -> some View {
        let end = calendar.dateInterval(of: .weekOfYear, for: selected)!.end
        let later = groups.filter { $0.key > selected && $0.key < end }.values.reduce(0) { $0 + $1.count }
        let items = groups[selected] ?? []
        return VStack(alignment: .leading, spacing: 16) {
            Text(selected, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                .font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.75)
                .accessibilityAddTraits(.isHeader)
            if releases.isEmpty {
                status()
            } else {
                if let first = items.first {
                    feature(first)
                    if items.count > 1 { dayReleases(Array(items.dropFirst()), day: selected) }
                }
                detailFooter(isEmpty: items.isEmpty, later: later)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func detailFooter(isEmpty: Bool, later: Int) -> some View {
        if isEmpty { Text("Nothing airs").foregroundStyle(.secondary) }
        if later > 0 {
            Divider()
            Text("Later this week: \(later)").foregroundStyle(.secondary)
        }
    }

    private func feature(_ release: UpcomingRelease, aspect: CGFloat = 16.0 / 9) -> some View {
        Button { navigate(release.item) } label: {
            Color.clear.aspectRatio(aspect, contentMode: .fit)
                .overlay {
                    GeometryReader { proxy in
                        hero(release, CGSize(width: proxy.size.width.rounded(), height: proxy.size.height.rounded()))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: tileRadius))
        }
        .buttonStyle(.plain)
        .contextMenu { releaseMenu(release) }
    }
    #endif

    @ViewBuilder private func releaseMenu(_ release: UpcomingRelease) -> some View {
        Button("Hide title") { hide(release) }
        DropShowMenuButton(item: release.item, model: droppedShows, isCurrent: canChange)
    }

    #if !os(tvOS)
    private func dayReleases(_ items: [UpcomingRelease], day: Date) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if day < period.interval.start || day >= period.interval.end {
                Text("Outside schedule").foregroundStyle(.secondary)
            } else if items.isEmpty {
                Text("Nothing airs").foregroundStyle(.secondary)
            }
            ForEach(items) { release in
                Button { navigate(release.item) } label: {
                    HStack(spacing: 14) {
                        artwork(release).frame(width: wide ? 80 : 48, height: wide ? 120 : 72)
                        caption(release)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { releaseMenu(release) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    #endif

    private func caption(_ release: UpcomingRelease) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: release.item.title).font(.headline).lineLimit(2)
            HStack {
                Text(release.cardCue)
                if release.datePrecision == .dateAndTime {
                    Text(release.date, format: .dateTime.hour().minute())
                }
            }
            .font(.subheadline).opacity(0.85)
        }
    }

}

#if os(tvOS)
private struct UpcomingWeekHeading: View {
    let week: DateInterval
    @Environment(\.calendar) private var calendar

    var body: some View {
        let last = calendar.date(byAdding: .day, value: -1, to: week.end)!
        let next = calendar.date(byAdding: .weekOfYear, value: 1, to: Date())!
        HStack(spacing: UpcomingCalendarSpacing.control) {
            if week.contains(.now) {
                Text("This week").font(.title3.bold())
            } else if week.contains(next) {
                Text("Next week").font(.title3.bold())
            }
            Text(week.start..<last, format: .interval.month(.abbreviated).day())
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .accessibilityAddTraits(.isHeader)
    }
}
#endif
#endif
