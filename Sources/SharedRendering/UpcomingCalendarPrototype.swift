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

package struct UpcomingPeriodHeader: View {
    let period: UpcomingPeriod
    @Binding var selected: Date
    @Environment(\.calendar) private var calendar
    #if os(tvOS)
    // tvOS sizes the circular control from the width of its label.
    @ScaledMetric(relativeTo: .body) private var arrowLabelWidth: CGFloat = 36
    #endif

    package init(period: UpcomingPeriod, selected: Binding<Date>) {
        self.period = period
        self._selected = selected
    }

    package var body: some View {
        HStack(spacing: UpcomingCalendarSpacing.control) {
            Group {
                if period.month {
                    Text(selected, format: .dateTime.month(.wide).year())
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
            arrow(period.next, forward: true)
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private func arrow(_ target: Date?, forward: Bool) -> some View {
        Button {
            if let target { selected = target }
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
    let artwork: (UpcomingRelease, _ tile: Bool) -> Artwork
    let hero: (UpcomingRelease, CGSize) -> Hero
    let card: (UpcomingRelease, CGFloat) -> Card
    let entryMarker: () -> AnyView
    let status: () -> Status
    let detailWidth: CGFloat
    let posterFraction: CGFloat

    package init(
        period: UpcomingPeriod, releases: [UpcomingRelease], selected: Binding<Date>,
        detailWidth: CGFloat = 0, posterFraction: CGFloat = 1,
        navigate: @escaping (MediaItem) -> Void, hide: @escaping (UpcomingRelease) -> Void,
        droppedShows: DroppedShowsModel? = nil, canChange: @escaping @MainActor () -> Bool = { true },
        @ViewBuilder artwork: @escaping (UpcomingRelease, _ tile: Bool) -> Artwork,
        @ViewBuilder hero: @escaping (UpcomingRelease, CGSize) -> Hero,
        @ViewBuilder card: @escaping (UpcomingRelease, CGFloat) -> Card,
        entryMarker: @escaping () -> AnyView = { AnyView(EmptyView()) },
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
        self.status = status
        self.detailWidth = detailWidth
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
    /// Keeps a lifted card and its shadow inside the scrolling release list.
    private let focusRoom: CGFloat = 40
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
        Group {
            if period.month && wide {
                HStack(alignment: .top, spacing: UpcomingCalendarSpacing.detail) {
                    VStack(spacing: gap) {
                        #if !os(tvOS)
                        UpcomingPeriodHeader(period: period, selected: $selected)
                        #endif
                        grid(groups: groups)
                    }
                    #if os(tvOS)
                    detail(groups)
                        .frame(width: detailWidth)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .focusSection()
                    #else
                    ScrollView { detail(groups).padding(.horizontal, 12) }
                        .id(selected)
                        .containerRelativeFrame(.horizontal) { width, _ in width * 0.32 }
                    #endif
                }
            } else {
                VStack(spacing: gap) {
                    #if !os(tvOS)
                    UpcomingPeriodHeader(period: period, selected: $selected)
                    #endif
                    if !period.month && releases.isEmpty {
                        status().frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if period.month {
                        ScrollView {
                            grid(groups: groups)
                            detail(groups).padding(.top)
                        }
                    } else if wide {
                        #if os(tvOS)
                        weekColumns(groups: groups)
                        #else
                        ScrollView { weekColumns(groups: groups) }
                        #endif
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
    }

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
                #if os(tvOS)
                .focusSection()
                #endif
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
        #if os(tvOS)
        // Without art the tile stays plain: a placeholder glyph would collide with the date.
        let pictured = items.first {
            !($0.item.artworkReferences(for: .squareHero) + $0.item.artworkReferences(for: .homeHero)).isEmpty
        }
        let focused = focusedDay == day
        let outlined = chosen && !focused
        let outline = palette.primaryText.opacity(0.5)
        let ring: CGFloat = 2
        #else
        let outlined = chosen
        let outline = palette.primaryText
        let ring: CGFloat = wide ? 3 : 2
        #endif
        return Button {
            selected = day
            #if os(tvOS)
            focusedRelease = items.first?.id
            #endif
        } label: {
            ZStack {
                // Opaque, so neighbours never show through while focus grows and shrinks.
                shape.fill(palette.backgroundBase)
                Group {
                    shape.fill(chosen ? palette.fill : palette.fillSubtle)
                    #if os(tvOS)
                    // Tiles here are big enough for the show's picture; elsewhere
                    // it stays in the day's details and the tile reads as a count.
                    if let pictured {
                        artwork(pictured, true)
                        LinearGradient(stops: ArtworkGradientRamp.fadingStops(peak: 0.75, from: 0, to: 0.9),
                                       startPoint: .top, endPoint: .bottom)
                    }
                    // The date sits in the corner, so its dots start where its digits do.
                    VStack(alignment: .dateLeading, spacing: dotSize * 0.5) {
                        dayNumber(day, overArtwork: pictured != nil)
                        releaseDots(items.count, overArtwork: pictured != nil)
                    }
                    .padding(dayInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    #else
                    VStack(spacing: dotSize) {
                        dayNumber(day)
                        releaseDots(items.count)
                    }
                    .padding(.vertical, dayInset)
                    #endif
                }
                .opacity(day < calendar.startOfDay(for: .now) && !chosen ? 0.4 : 1)
            }
            .frame(height: height)
            .clipShape(shape)
            .overlay {
                if outlined { shape.strokeBorder(outline, lineWidth: ring) }
            }
            .contentShape(shape)
            #if os(tvOS)
            .hoverEffect(.highlight)
            #endif
        }
        #if os(tvOS)
        .buttonStyle(.borderless)
        .buttonBorderShape(.roundedRectangle(radius: tileRadius))
        .focused($focusedDay, equals: day)
        // Spatial entry from the rail can otherwise select a later week before the page hands off focus.
        .disabled(!hasEnteredGrid && !chosen)
        // The system enlarges tiles this small by about 27%; this keeps the lift inside the gaps.
        .scaleEffect(focused ? 0.87 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: focused)
        .zIndex(focused ? 1 : 0)
        #else
        .buttonStyle(.plain)
        #endif
        .disabled(day < period.interval.start || day >= period.interval.end)
        .background { if chosen { entryMarker() } }
        .accessibilityLabel(Text(day, format: .dateTime.weekday().month().day()))
        .accessibilityValue(Text("^[\(items.count) release](inflect: true)"))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    #if os(tvOS)
    private var dotSize: CGFloat { 12 * textScale }
    #else
    private var dotSize: CGFloat { (wide ? 6 : 4.5) * textScale }
    #endif

    /// One dot per release, as many as fit up to five, under the date. A numeral
    /// here would read as another date. Days without releases keep the row so
    /// numbers line up.
    private func releaseDots(_ count: Int, overArtwork: Bool = false) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach([5, 4, 3, 2], id: \.self) { limit in
                HStack(spacing: dotSize * 0.6) {
                    ForEach(0..<min(count, limit), id: \.self) { _ in
                        Circle().frame(width: dotSize, height: dotSize)
                    }
                }
            }
        }
        .foregroundStyle(overArtwork ? AnyShapeStyle(.white) : AnyShapeStyle(palette.secondaryText))
        .frame(height: dotSize)
        .accessibilityHidden(true)
    }

    /// The filled circle always means today; selection is an outline, and focus on tvOS is the system's.
    private func dayNumber(_ day: Date, overArtwork: Bool = false) -> some View {
        let today = calendar.isDateInToday(day)
        #if os(tvOS)
        // Every date starts at the same two-digit edge; today stays centred in its circle.
        let number = ZStack(alignment: today ? .center : .leading) {
            Text(28, format: .number).hidden()
            Text(day, format: .dateTime.day())
        }
        .alignmentGuide(.dateLeading) { $0[.leading] }
        #else
        let number = Text(day, format: .dateTime.day())
        #endif
        return number
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(today ? palette.onAccent : overArtwork ? .white : palette.primaryText)
            .frame(width: dayCircle, height: dayCircle)
            .background { if today { Circle().fill(palette.accent) } }
    }

    private func detail(_ groups: [Date: [UpcomingRelease]]) -> some View {
        let end = calendar.dateInterval(of: .weekOfYear, for: selected)!.end
        let later = groups.filter { $0.key > selected && $0.key < end }.values.reduce(0) { $0 + $1.count }
        let items = groups[selected] ?? []
        return VStack(alignment: .leading, spacing: 16) {
            #if !os(tvOS)
            Text(selected, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                .font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.75)
                .accessibilityAddTraits(.isHeader)
            #endif
            if releases.isEmpty {
                status()
            } else {
                #if os(tvOS)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(items) { feature($0, aspect: items.count > 2 ? 2.6 : 16.0 / 9) }
                        detailFooter(isEmpty: items.isEmpty, later: later)
                    }
                    .padding(.horizontal, focusRoom)
                    .padding(.vertical, 20)
                }
                .id(selected)
                .accessibilityIdentifier("upcoming.month.releases")
                .scrollIndicators(.hidden)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 40)
                    }
                }
                .padding(.horizontal, -focusRoom)
                .padding(.top, -16)
                #else
                if let first = items.first {
                    feature(first)
                    if items.count > 1 { dayReleases(Array(items.dropFirst()), day: selected) }
                }
                detailFooter(isEmpty: items.isEmpty, later: later)
                #endif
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
        #if os(tvOS)
        .buttonStyle(.card)
        .buttonBorderShape(.roundedRectangle(radius: tileRadius))
        .focused($focusedRelease, equals: release.id)
        .zIndex(focusedRelease == release.id ? 1 : 0)
        #else
        .buttonStyle(.plain)
        #endif
        .contextMenu { releaseMenu(release) }
    }

    @ViewBuilder private func releaseMenu(_ release: UpcomingRelease) -> some View {
        Button("Hide title") { hide(release) }
        DropShowMenuButton(item: release.item, model: droppedShows, isCurrent: canChange)
    }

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
                        poster(release).frame(width: wide ? 80 : 48, height: wide ? 120 : 72)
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

    private func poster(_ release: UpcomingRelease) -> some View {
        artwork(release, false)
    }
}

#if os(tvOS)
private extension HorizontalAlignment {
    enum DateLeading: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[.leading] }
    }

    static let dateLeading = HorizontalAlignment(DateLeading.self)
}
#endif
#endif
