#if canImport(SwiftUI)
    import SwiftUI
    import CoreModels
    import CoreUI

    public extension View {
        func homeEditorSnapshot(_ snapshot: any HomeContentSnapshotProviding) -> some View {
            environment(\.homeContentSnapshot, snapshot)
                .environment(\.upcomingRowPreview, { title, releases, layout, spoilers, isShowcase in
                    AnyView(UpcomingHomeRow(
                        title: title, releases: releases, layout: layout, spoilers: spoilers,
                        isShowcase: isShowcase, onSeeAll: nil
                    ).homePreviewPresentation(isShowcase: isShowcase))
                })
        }

        func refreshHomeAtContentBoundaries(
            _ model: HomeViewModel, visibility: HomeLibraryVisibility, isVisible: Bool
        ) -> some View {
            background {
                if isVisible {
                    HomeContentBoundaryObserver(model: model, visibility: visibility)
                        .id(ObjectIdentifier(model))
                }
            }
        }
    }

    private struct HomeContentBoundaryObserver: View {
        let model: HomeViewModel
        let visibility: HomeLibraryVisibility
        var body: some View {
            let boundary = model.nextEpisodeBoundary(for: visibility)
            let listDeadline = model.nextMDBListRefresh
            Color.clear.frame(width: 0, height: 0)
                .task(id: visibility.rowCustomization?.resolvedDefaults) {
                    await model.refreshServerLayoutIfNeeded(for: visibility)
                }
                .task(id: boundary) {
                    guard let boundary else { return }
                    do {
                        try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow)))
                    } catch { return }
                    guard !Task.isCancelled else { return }
                    model.recheckEpisodeRelease(at: boundary, for: visibility)
                }
                .task(id: listDeadline) {
                    guard let listDeadline else { return }
                    do {
                        try await Task.sleep(for: .seconds(max(0, listDeadline.timeIntervalSinceNow)))
                    } catch { return }
                    guard !Task.isCancelled else { return }
                    model.refreshMDBListsIfDue(at: listDeadline)
                }
        }
    }

    public struct UpcomingView<TrailingToolbar: ToolbarContent>: View {
        @Bindable private var model: UpcomingFeedModel
        #if DEBUG
        @Environment(\.mediaItemNavigator) private var navigate
        @Environment(\.calendar) private var calendar
        #endif
        @Environment(\.themePalette) private var palette
        @Environment(\.plozzMetrics) private var metrics
        @Environment(\.plozzCardStyle) private var cardStyle
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var agendaSize = CGSize.zero
        @State private var dateScrollRequest: UUID?
        #if os(tvOS)
            @Environment(\.plozzNavigationContentInset) private var navigationInset
            @Environment(\.plozzTopNavigationContentInsets) private var topNavigationInsets
            @State private var didChooseCalendarDate = false
            @State private var dateFocusRequest: UUID?
            @State private var displayedWeek = Calendar.current.startOfDay(for: Date())
            @State private var headerHeight: CGFloat = 0
            private let headerSpacing = PlozzTheme.Spacing.medium + PlozzTheme.Spacing.xxSmall
            @FocusState private var calendarIsFocused: Bool
        #elseif os(iOS)
            @Environment(\.horizontalSizeClass) private var sizeClass
            @State private var availableSize = CGSize.zero
            @State private var calendarIsMinimized = false
            @State private var scrollPosition = ScrollPosition(
                id: Calendar.current.startOfDay(for: Date()), anchor: .top
            )
            @State private var hasScrolledAgenda = false
            @State private var todayDetent = UpcomingScrollDetent()
        #endif
        @State private var selectedDay = Calendar.current.startOfDay(for: Date())
        @State private var showingCalendar = false
        private let interval: DateInterval
        private let trailingToolbar: TrailingToolbar

        public init(
            model: UpcomingFeedModel, interval: DateInterval,
            @ToolbarContentBuilder trailingToolbar: () -> TrailingToolbar
        ) {
            self.model = model
            self.interval = interval
            self.trailingToolbar = trailingToolbar()
        }

        public init(model: UpcomingFeedModel, interval: DateInterval)
        where TrailingToolbar == ToolbarItemGroup<EmptyView> {
            self.model = model
            self.interval = interval
            // EmptyView itself only conforms to ToolbarContent on OS 27 and later.
            self.trailingToolbar = ToolbarItemGroup(placement: .topBarTrailing) { EmptyView() }
        }

        public var body: some View {
            #if DEBUG && os(iOS)
            Group {
                if model.layout == .timeline {
                    timeline
                } else {
                    VStack(spacing: 8) { calendarPage(calendarPeriod) }
                        .navigationTitle(Text(verbatim: ""))
                        .toolbarTitleDisplayMode(.inlineLarge)
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarTrailing) { UpcomingFilterMenu(model: model) }
                            .plozziOSPageActions()
                            trailingToolbar
                        }
                }
            }
            .toolbar { ToolbarItem(placement: .topBarLeading) { layoutPicker } }
            .tint(palette.primaryText)
            #else
            timeline
            #endif
        }

        #if DEBUG && (os(iOS) || os(tvOS))
        private var layoutPicker: some View {
            Menu {
                Picker("View", selection: $model.layout) {
                    ForEach([UpcomingFeedModel.Layout.timeline, .week, .month], id: \.self) {
                        layoutTitle($0).tag($0)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    layoutTitle(model.layout)
                    Image(systemName: "chevron.down").imageScale(.small)
                }
                .fontWeight(.semibold)
                .fixedSize()
            }
            .accessibilityLabel("View")
            .accessibilityValue(layoutTitle(model.layout))
            .accessibilityIdentifier("upcoming.layout")
        }

        private func layoutTitle(_ layout: UpcomingFeedModel.Layout) -> Text {
            switch layout {
            case .timeline: Text("Timeline")
            case .week: Text("Week")
            case .month: Text("Month")
            }
        }

        private var calendarPeriod: UpcomingPeriod {
            #if os(tvOS)
            let bounds = calendarInterval
            #else
            let bounds = interval
            #endif
            return UpcomingPeriod(selected: selectedDay, month: model.layout == .month, interval: bounds, calendar: calendar)
        }

        private var detailWidth: CGFloat { (agendaContentWidth * 0.3).rounded() }

        @ViewBuilder private func calendarPage(_ period: UpcomingPeriod) -> some View {
            UpcomingCalendarPrototype(
                period: period, releases: upcomingAgendaReleases(model.visibleReleases),
                selected: $selectedDay, detailWidth: detailWidth,
                posterFraction: metrics.posterWidth / metrics.cardSlotWidth(for: .poster, cardStyle: cardStyle),
                navigate: { navigate?($0) }, hide: model.hide, droppedShows: model.droppedShows
            ) { release, tile in
                if tile {
                    FeaturedCardArtwork(item: release.item, size: CGSize(width: 240, height: 240),
                                        release: release) { EmptyView() }
                        .pictureOnly()
                } else {
                    PosterCardView(item: release.item, style: .poster) {}
                        .artworkOnly(cornerRadius: 8, playbackTextSize: 0, playbackInset: 0,
                                     showsPlaybackIndicators: false, showsCornerStatus: false)
                }
            } hero: { release, size in
                FeaturedCardArtwork(item: release.item, size: size, usesNativeClipping: true,
                                    subtitle: SeriesUpcoming.releaseLine(for: release), release: release) { EmptyView() }
                    .hidingReleaseDate()
            } card: { release, width in
                UpcomingReleaseCard(release: release)
                    .environment(\.plozzMetrics, metrics.scalingPosters(by: width / metrics.cardSlotWidth(for: .poster, cardStyle: cardStyle)))
                    .environment(\.plozzCardCaptionView, .home)
                    .frame(width: width)
                    .navigationEntryFocus(release.date >= selectedDay ? .content : nil)
            } entryMarker: {
                AnyView(Color.clear.navigationEntryFocus(.content))
            } status: {
                UpcomingFeedStatus(model: model)
            }
            .environment(\.plozzArtworkArea, .homeRows)
            .plozzActionButton(role: .secondary)
            #if os(tvOS)
            .frame(height: period.month ? max(420, agendaHeight - headerHeight - headerSpacing) : nil)
            #endif
            .onAppear { model.refreshIfStale() }
            #if os(iOS)
            if model.lastHiddenTitle != nil {
                Button("Undo hide", action: model.undoHide)
            }
            #endif
        }
        #endif

        @ViewBuilder private var timeline: some View {
            let visibleReleases = upcomingAgendaReleases(model.visibleReleases)
            ScrollViewReader { proxy in
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 0) {
                        ScrollView {
                            #if os(tvOS)
                            VStack(alignment: .leading, spacing: headerSpacing) {
                                #if DEBUG
                                let period = model.layout == .timeline ? nil : calendarPeriod
                                let header = tvHeader(period: period)
                                #else
                                let header = HStack(spacing: 32) {
                                    Text("Upcoming").font(.title.bold())
                                    Spacer()
                                    HStack(spacing: 20) {
                                        calendarButton
                                        UpcomingFilterMenu(model: model)
                                    }
                                }
                                #endif
                                header
                                    .plozzActionButton(role: .secondary)
                                    .focusSection()
                                    .navigationEntryFocus(.fallback)
                                    .id("upcoming.header")
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0.rounded() }
                                #if DEBUG
                                if let period { calendarPage(period) } else { timelineAgenda(visibleReleases) }
                                #else
                                timelineAgenda(visibleReleases)
                                #endif
                            }
                            .padding(.vertical)
                            .padding(.horizontal, PlozzTheme.Metrics.screenPadding + metrics.railShadowClearance)
                            #else
                            UpcomingAgenda(
                                model: model, selectedDay: selectedDay,
                                minimumLastDayHeight: agendaHeight, contentWidth: agendaContentWidth
                            )
                            #if os(iOS)
                            .environment(\.plozzMetrics, agendaMetrics)
                            .environment(\.upcomingScrollDetent, todayDetent)
                            .background {
                                UpcomingScrollProbe(
                                    detent: todayDetent, role: .container, reduceMotion: reduceMotion,
                                    onScrollToToday: {
                                        requestDateScroll(to: Calendar.current.startOfDay(for: Date()))
                                    }
                                )
                            }
                            #endif
                            .opacity(visibleReleases.isEmpty ? 0 : 1)
                            .accessibilityHidden(visibleReleases.isEmpty)
                            #endif
                        }
                        #if os(iOS)
                        .overlay {
                            if visibleReleases.isEmpty {
                                UpcomingFeedStatus(model: model)
                                    .padding()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .onGeometryChange(for: CGSize.self) { roundedSize($0.size) } action: { agendaSize = $0 }
                        .contentMargins(.horizontal, agendaInset, for: .scrollContent)
                        .contentMargins(.vertical, 16, for: .scrollContent)
                        .scrollPosition($scrollPosition, anchor: .top)
                        .scrollTargetBehavior(UpcomingScrollTargetBehavior(state: todayDetent.targetState))
                        .onScrollPhaseChange { _, newPhase in
                            if newPhase == .interacting {
                                hasScrolledAgenda = true
                                dateScrollRequest = nil
                                scrollPosition.isPositionedByUser = true
                            }
                            todayDetent.phaseChanged(to: newPhase)
                        }
                        .modifier(UpcomingScrollEdge())
                        .onChange(of: visibleReleases.map(\.id)) { todayDetent.holdPositionForContentChange() }
                        .task(id: agendaSize.width) {
                            guard agendaSize.width > 0, !hasScrolledAgenda, dateScrollRequest == nil else { return }
                            await Task.yield()
                            guard !Task.isCancelled, !hasScrolledAgenda, dateScrollRequest == nil else { return }
                            scrollPosition.scrollTo(id: selectedDay, anchor: .top)
                        }
                        .task(id: dateScrollRequest) {
                            guard let request = dateScrollRequest else { return }
                            // Mount empty date targets before issuing the animated command.
                            await Task.yield()
                            guard !Task.isCancelled, dateScrollRequest == request, !hasScrolledAgenda else { return }
                            todayDetent.scrollToDate {
                                scrollPosition.scrollTo(id: selectedDay, anchor: .top)
                            }
                        }
                        #else
                        .frame(maxWidth: .infinity)
                        .navigationEntryFocus(model.isLoading && visibleReleases.isEmpty ? .pending : nil)
                        .onGeometryChange(for: CGSize.self) { roundedSize($0.size) } action: { agendaSize = $0 }
                        // Reserve focus lift inside the scroll clip without moving the row keyline.
                        .padding(.horizontal, -metrics.railShadowClearance)
                        .task(id: dateScrollRequest) {
                            guard let request = dateScrollRequest else { return }
                            await Task.yield()
                            guard !Task.isCancelled, dateScrollRequest == request else { return }
                            if model.visibleReleases.contains(where: { $0.date >= selectedDay }) {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                                    proxy.scrollTo(selectedDay, anchor: .top)
                                }
                            } else {
                                proxy.scrollTo("upcoming.header", anchor: .top)
                                calendarIsFocused = true
                            }
                        }
                        #endif
                        #if os(iOS)
                        if showsInlineCalendar {
                            UpcomingCalendar(
                                selectedDay: calendarSelection, interval: interval, dismissesOnSelection: false
                            )
                            .transition(.opacity)
                        }
                        #endif
                    }
                    if model.lastHiddenTitle != nil {
                        Button("Undo hide", action: model.undoHide)
                            #if os(tvOS)
                            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
                            #endif
                    }
                }
                #if os(tvOS)
                .padding(.leading, navigationInset)
                .padding(.top, topNavigationInsets.top)
                #else
                .navigationTitle(Text(verbatim: ""))
                .toolbarTitleDisplayMode(.inlineLarge)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        calendarButton
                        UpcomingFilterMenu(model: model)
                    }
                    .plozziOSPageActions()
                    trailingToolbar
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { availableSize = $0 }
                .onChange(of: supportsInlineCalendar) { _, supported in
                    if supported { showingCalendar = false }
                }
                #endif
                .tint(palette.primaryText)
                .onAppear { model.refreshIfStale() }
                #if os(tvOS)
                .sheet(isPresented: $showingCalendar, onDismiss: {
                    if didChooseCalendarDate {
                        didChooseCalendarDate = false
                        requestDateScroll(to: selectedDay)
                    }
                }) {
                    UpcomingCalendar(selectedDay: Binding(
                        get: { selectedDay },
                        set: {
                            selectedDay = Calendar.current.startOfDay(for: $0)
                            didChooseCalendarDate = true
                        }
                    ), interval: calendarInterval)
                }
                #endif
            }
        }

        private var calendarButton: some View {
            Button("Calendar", systemImage: "calendar") {
                #if os(iOS)
                if supportsInlineCalendar {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        calendarIsMinimized.toggle()
                    }
                } else {
                    showingCalendar = true
                }
                #else
                showingCalendar = true
                #endif
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel(calendarActionTitle)
            .accessibilityValue(Text(selectedDay, format: .dateTime.month().day()))
            .accessibilityIdentifier("upcoming.calendar")
            .help(calendarActionTitle)
            #if os(tvOS)
            .focused($calendarIsFocused)
            #endif
            #if os(iOS)
            .accessibilityAddTraits(showsInlineCalendar ? .isSelected : [])
            .popover(isPresented: $showingCalendar) {
                UpcomingCalendar(selectedDay: calendarSelection, interval: interval)
                    .presentationCompactAdaptation(.popover)
            }
            #endif
        }

        /// Layout can report widths that differ only by floating-point error; storing those re-lays out the page forever.
        nonisolated private func roundedSize(_ size: CGSize) -> CGSize {
            CGSize(width: size.width.rounded(), height: size.height.rounded())
        }

        private var agendaHeight: CGFloat {
            max(0, agendaSize.height - 32)
        }

        private var agendaContentWidth: CGFloat {
            #if os(iOS)
            max(0, agendaSize.width - 2 * agendaInset)
            #else
            max(0, agendaSize.width - 2 * (PlozzTheme.Metrics.screenPadding + metrics.railShadowClearance))
            #endif
        }

        private func requestDateScroll(to day: Date) {
            #if os(iOS)
            todayDetent.prepareForDateScroll()
            scrollPosition.isPositionedByUser = true
            #endif
            selectedDay = Calendar.current.startOfDay(for: day)
            #if os(tvOS)
            displayedWeek = selectedDay
            let hasDestination = model.visibleReleases.contains { $0.date >= selectedDay }
            dateFocusRequest = hasDestination ? UUID() : nil
            #else
            hasScrolledAgenda = false
            #endif
            dateScrollRequest = UUID()
        }

        #if os(tvOS)
        private var calendarInterval: DateInterval {
            DateInterval(
                start: min(interval.end, max(interval.start, Calendar.current.startOfDay(for: Date()))),
                end: interval.end
            )
        }
        #endif

        #if os(iOS)
        private var calendarSelection: Binding<Date> {
            Binding(
                get: { selectedDay },
                set: {
                    requestDateScroll(to: $0)
                    showingCalendar = false
                }
            )
        }

        private var agendaMetrics: PlozzMetrics {
            guard sizeClass == .compact else { return metrics }
            return PlozziOSPosterGridLayout.compactAgendaMetrics(
                viewport: agendaSize.width,
                inset: PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing),
                metrics: metrics, cardStyle: cardStyle
            )
        }

        private var agendaInset: CGFloat {
            PlozziOSMediaRailLayout.artworkAlignedInset(
                PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing),
                metrics: metrics, cardStyle: cardStyle
            )
        }
        #endif

        private var calendarActionTitle: Text {
            #if os(iOS)
            if supportsInlineCalendar {
                return showsInlineCalendar ? Text("Hide calendar") : Text("Show calendar")
            }
            #endif
            return Text("Calendar")
        }

        #if os(iOS)
            private var supportsInlineCalendar: Bool {
                sizeClass == .regular && availableSize.width >= 800 && availableSize.height >= 500
            }

            private var showsInlineCalendar: Bool {
                supportsInlineCalendar && !calendarIsMinimized
            }

            private struct UpcomingScrollEdge: ViewModifier {
                func body(content: Content) -> some View {
                    if #available(iOS 26.0, *) {
                        content.scrollEdgeEffectStyle(.soft, for: .top)
                    } else {
                        content
                    }
                }
            }
        #endif

        #if os(tvOS)
        private func timelineAgenda(_ visibleReleases: [UpcomingRelease]) -> some View {
            UpcomingTVAgenda(
                model: model,
                selectedDay: Binding(get: { selectedDay }, set: requestDateScroll),
                displayedWeek: $displayedWeek,
                interval: calendarInterval, hasReleases: !visibleReleases.isEmpty,
                minimumLastDayHeight: visibleReleases.isEmpty
                    ? max(0, agendaHeight - headerHeight - headerSpacing) : agendaHeight,
                contentWidth: agendaContentWidth,
                focusRequest: dateFocusRequest,
                onFocusRequestHandled: { request in
                    if dateFocusRequest == request { dateFocusRequest = nil }
                }
            )
        }

        #if DEBUG
        private func tvHeader(period: UpcomingPeriod?) -> some View {
            let showsDetail = period?.month == true
            return HStack(spacing: showsDetail ? UpcomingCalendarSpacing.detail : PlozzTheme.Spacing.medium) {
                if let period {
                    UpcomingPeriodHeader(period: period, selected: $selectedDay)
                } else {
                    UpcomingCalendarWeek(containing: displayedWeek, calendar: calendar).heading
                        .font(.title3.bold())
                        .foregroundStyle(palette.primaryText)
                    Spacer()
                    calendarButton.buttonBorderShape(.circle)
                }
                HStack(spacing: PlozzTheme.Spacing.medium) {
                    if showsDetail {
                        Text(selectedDay, format: .dateTime.weekday(.abbreviated).day())
                            .font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.75)
                            .accessibilityLabel(Text(selectedDay, format: .dateTime.weekday(.wide).month(.wide).day().year()))
                            .accessibilityAddTraits(.isHeader)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    UpcomingFilterMenu(model: model)
                        .buttonBorderShape(.circle)
                    layoutPicker
                }
                .frame(width: showsDetail ? detailWidth : nil)
            }
        }
        #endif
        #endif
    }

    #if os(tvOS)
    private struct UpcomingTVAgenda: View {
        let model: UpcomingFeedModel
        @Binding var selectedDay: Date
        @Binding var displayedWeek: Date
        let interval: DateInterval
        let hasReleases: Bool
        let minimumLastDayHeight: CGFloat
        let contentWidth: CGFloat
        let focusRequest: UUID?
        let onFocusRequestHandled: (UUID) -> Void
        @Environment(\.plozzMetrics) private var metrics
        @State private var weekHeight: CGFloat = 0

        var body: some View {
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                UpcomingWeekCalendar(selectedDay: $selectedDay, displayedWeek: $displayedWeek, interval: interval)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { weekHeight = $0 }
                if hasReleases {
                    UpcomingAgenda(
                        model: model, selectedDay: selectedDay,
                        minimumLastDayHeight: minimumLastDayHeight, contentWidth: contentWidth,
                        focusRequest: focusRequest, onFocusRequestHandled: onFocusRequestHandled
                    )
                } else {
                    UpcomingFeedStatus(model: model)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: max(0, minimumLastDayHeight - weekHeight - metrics.rowSpacing)
                        )
                }
            }
        }
    }
    #endif

    private func upcomingAgendaReleases(_ releases: [UpcomingRelease]) -> [UpcomingRelease] {
        #if os(tvOS)
        let today = Calendar.current.startOfDay(for: Date())
        return releases.filter { $0.date >= today }
        #else
        return releases
        #endif
    }

    struct UpcomingFeedStatus: View {
        let model: UpcomingFeedModel
        @Environment(\.plozzSeerConnected) private var seerConnected

        var body: some View {
            let releases = upcomingAgendaReleases(model.releases)
            let visibleReleases = upcomingAgendaReleases(model.visibleReleases)
            if model.isLoading {
                ProgressView("Updating releases")
            } else if releases.isEmpty, model.failedSourceCount > 0 {
                ContentUnavailableView {
                    Label("Couldn't load releases", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Retry") { model.refreshRevision += 1 }
                        .accessibilityIdentifier("upcoming.retry")
                }
                .plozzActionButton(role: .secondary)
            } else if !releases.isEmpty, visibleReleases.isEmpty {
                ContentUnavailableView {
                    Label("No matching releases", systemImage: "line.3.horizontal.decrease")
                } actions: {
                    if model.filters != UpcomingFilters() {
                        Button("Reset filters") { model.filters = UpcomingFilters() }
                            .accessibilityIdentifier("upcoming.resetFilters")
                    }
                    if !model.hiddenTitles.isEmpty {
                        Button("Restore hidden titles", action: model.restoreHiddenTitles)
                            .accessibilityIdentifier("upcoming.restoreHidden")
                    }
                }
                .plozzActionButton(role: .secondary)
            } else if model.failedSourceCount > 0 {
                HStack {
                    Text("Some sources couldn't refresh.").foregroundStyle(.secondary)
                    Button("Retry") { model.refreshRevision += 1 }
                }
            } else if visibleReleases.isEmpty {
                ContentUnavailableView(
                    "Nothing upcoming yet", systemImage: "calendar",
                    description: seerConnected
                        ? Text("Shows and movies you watch, watchlist, or request appear here.")
                        : Text("Shows and movies you watch or watchlist appear here.")
                )
            }
        }
    }

    private struct UpcomingFilterMenu: View {
        @Bindable var model: UpcomingFeedModel

        var body: some View {
            Menu {
                Picker("Type", selection: $model.filters.mediaType) {
                    ForEach(UpcomingFilters.MediaType.allCases, id: \.self) {
                        Text($0.title).tag($0)
                    }
                }
                Section {
                    ForEach(UpcomingInterest.allCases, id: \.self) { interest in
                        Toggle(
                            interest.title,
                            isOn: Binding(
                                get: { model.filters.interests.contains(interest) },
                                set: { enabled in
                                    if enabled {
                                        model.filters.interests.insert(interest)
                                    } else {
                                        model.filters.interests.remove(interest)
                                    }
                                }
                            ))
                    }
                }
                Toggle("Season premieres only", isOn: $model.filters.premieresOnly)
                Toggle("Hide watched movies", isOn: $model.filters.hideWatchedMovies)
                Button("Reset filters") { model.filters = UpcomingFilters() }
                if !model.hiddenTitles.isEmpty {
                    Button("Restore hidden titles", action: model.restoreHiddenTitles)
                }
                Button("Refresh") { model.refreshRevision += 1 }
            } label: {
                Label("Filters", systemImage: "line.3.horizontal.decrease")
                    .labelStyle(.iconOnly)
            }
            .accessibilityIdentifier("upcoming.filters")
            .help("Filters")
        }
    }

    struct UpcomingAgenda: View {
        let model: UpcomingFeedModel
        let selectedDay: Date
        let minimumLastDayHeight: CGFloat
        let contentWidth: CGFloat
        var focusRequest: UUID?
        var onFocusRequestHandled: ((UUID) -> Void)?
        @Environment(\.plozzMetrics) private var metrics
        @Environment(\.plozzCardStyle) private var cardStyle

        var body: some View {
            let calendar = Calendar.current
            let groups = Dictionary(grouping: upcomingAgendaReleases(model.visibleReleases)) { calendar.startOfDay(for: $0.date) }
            #if os(iOS)
                let days = Set(groups.keys).union([selectedDay, calendar.startOfDay(for: Date())]).sorted()
            #else
                let days = Set(groups.keys).union([selectedDay]).sorted()
            #endif
            #if os(tvOS)
                let visibleDays = days.filter { $0 >= calendar.startOfDay(for: Date()) }
                let spacing = metrics.cardSpacing
                let gridMetrics = metrics
                let width = metrics.portraitRowSlotWidth(
                    viewportWidth: contentWidth, leadingInset: 0, cardStyle: cardStyle
                )
                let columns = [GridItem(.adaptive(minimum: width, maximum: width), spacing: spacing, alignment: .topLeading)]
            #else
                let visibleDays = days
                let layout = PlozziOSPosterGridLayout(contentWidth: contentWidth, metrics: metrics, cardStyle: cardStyle)
                let gridMetrics = layout.metrics
                let width = gridMetrics.cardSlotWidth(for: .poster, cardStyle: cardStyle)
                let columns = Array(
                    repeating: GridItem(.fixed(width), spacing: layout.spacing, alignment: .topLeading),
                    count: layout.columns
                )
            #endif
            #if os(iOS)
            VStack(alignment: .leading, spacing: 28) {
                dateGroups(visibleDays, groups: groups, columns: columns, metrics: gridMetrics, width: width)
                refreshError
            }
            .frame(width: contentWidth > 0 ? contentWidth : nil, alignment: .leading)
            #else
            VStack(alignment: .leading, spacing: 20) {
                dateGroups(visibleDays, groups: groups, columns: columns, metrics: gridMetrics, width: width)
                refreshError
            }
            #endif
        }

        @ViewBuilder
        private var refreshError: some View {
            if !model.isLoading, model.failedSourceCount > 0 {
                UpcomingFeedStatus(model: model).frame(maxWidth: .infinity)
            }
        }

        @ViewBuilder
        private func dateGroups(
            _ days: [Date], groups: [Date: [UpcomingRelease]],
            columns: [GridItem], metrics: PlozzMetrics, width: CGFloat
        ) -> some View {
            #if os(iOS)
            // Date targets must stay mounted when scrolling through history.
            // The poster grids still create their rows lazily.
            VStack(alignment: .leading, spacing: 28) {
                dateGroupContent(days, groups: groups, columns: columns, metrics: metrics, width: width)
            }
            .scrollTargetLayout()
            #else
            LazyVStack(alignment: .leading, spacing: metrics.rowSpacing) {
                dateGroupContent(days, groups: groups, columns: columns, metrics: metrics, width: width)
            }
            .focusSection()
            #endif
        }

        private func dateGroupContent(
            _ days: [Date], groups: [Date: [UpcomingRelease]],
            columns: [GridItem], metrics: PlozzMetrics, width: CGFloat
        ) -> some View {
            let focusTargetID = model.visibleReleases.first { $0.date >= selectedDay }?.id
            return ForEach(days, id: \.self) { day in
                Group {
                    #if os(tvOS)
                    MediaRowSection(title: dayTitle(day), leadingInset: 0) {
                        if let releases = groups[day], !releases.isEmpty {
                            MediaRowScroll(
                                metrics: metrics,
                                leadingInset: metrics.cardRowLeadingPadding(0, cardStyle: cardStyle),
                                trailingInset: PlozzTheme.Metrics.screenPadding
                            ) {
                                ForEach(releases) { release in
                                    UpcomingReleaseCard(
                                        release: release,
                                        focusRequest: release.id == focusTargetID ? focusRequest : nil,
                                        onFocusRequestHandled: onFocusRequestHandled
                                    )
                                        .frame(width: width)
                                        .contextMenu {
                                            Button("Hide title") { model.hide(release) }
                                            DropShowMenuButton(item: release.item, model: model.droppedShows)
                                        }
                                        .navigationEntryFocus(day >= selectedDay ? .content : nil)
                                }
                            }
                            .padding(.top, metrics.railTopClearanceOffset)
                            .padding(.bottom, metrics.railBottomClearanceOffset)
                        }
                    }
                    .environment(\.plozzNavigationContentInset, 0)
                    #else
                    VStack(alignment: .leading, spacing: 12) {
                        dayTitle(day)
                            .font(PlozziOSMediaRailLayout.headingFont)
                            .padding(.horizontal, cardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin)
                            .accessibilityAddTraits(.isHeader)
                        releaseGrid(groups[day] ?? [], columns: columns, metrics: metrics, width: width)
                    }
                    #endif
                }
                .environment(\.plozzCardCaptionView, .home)
                .frame(minHeight: day == days.last ? minimumLastDayHeight : 0, alignment: .top)
                #if os(tvOS)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                #else
                .background {
                    if Calendar.current.isDateInToday(day) {
                        UpcomingTodayAnchor()
                    }
                }
                #endif
                .id(day)
            }
        }

        private func dayTitle(_ day: Date) -> Text {
            let calendar = Calendar.current
            if calendar.isDateInToday(day) { return Text("Today") }
            if calendar.isDateInTomorrow(day) { return Text("Tomorrow") }
            if calendar.isDateInYesterday(day) { return Text("Yesterday") }
            let format = Date.FormatStyle.dateTime.weekday(.wide).month(.abbreviated).day()
            return Text(day, format: calendar.component(.year, from: day) == calendar.component(.year, from: Date())
                        ? format : format.year())
        }

        private func releaseGrid(
            _ releases: [UpcomingRelease], columns: [GridItem], metrics: PlozzMetrics, width: CGFloat
        ) -> some View {
            LazyVGrid(columns: columns, alignment: .leading, spacing: metrics.gridSpacing) {
                ForEach(releases) { release in
                    UpcomingReleaseCard(release: release)
                        .environment(\.plozzMetrics, metrics)
                        .frame(width: width)
                        .contextMenu {
                            Button("Hide title") { model.hide(release) }
                            DropShowMenuButton(item: release.item, model: model.droppedShows)
                        }
                        .navigationEntryFocus(Calendar.current.startOfDay(for: release.date) >= selectedDay ? .content : nil)
                }
            }
        }
    }

    public struct UpcomingHomeRow: View {
        public let title: Text
        public let releases: [UpcomingRelease]
        public let onSeeAll: (() -> Void)?
        private let onFocusEntered: (() -> Void)?
        private let onFocusChange: ((MediaItem?) -> Void)?
        private let onCardFocused: ((MediaItem) -> Void)?
        @Environment(\.mediaItemNavigator) private var navigate
        private let isShowcase: Bool
        private let layout: CollectionSection.CardStyle?
        private let spoilers: SpoilerSettings
        private var posterStyle: PosterCardView.Style { layout == .landscape ? .landscape : .poster }
        #if os(tvOS)
        @State private var focusedRelease: UpcomingRelease.ID?
        #endif

        #if os(iOS)
            @Environment(\.plozzCardStyle) private var cardStyle
            @Environment(\.mediaItemArtworkNavigator) private var navigateArtwork
        #endif

        public init(
            title: Text = Text("Upcoming"),
            releases: [UpcomingRelease],
            layout: CollectionSection.CardStyle? = nil, spoilers: SpoilerSettings = .default,
            isShowcase: Bool = false,
            onFocusEntered: (() -> Void)? = nil,
            onFocusChange: ((MediaItem?) -> Void)? = nil,
            onCardFocused: ((MediaItem) -> Void)? = nil,
            onSeeAll: (() -> Void)?
        ) {
            self.title = title
            self.releases = releases
            self.layout = layout
            self.spoilers = spoilers
            self.isShowcase = isShowcase
            self.onSeeAll = onSeeAll
            self.onFocusEntered = onFocusEntered
            self.onFocusChange = onFocusChange
            self.onCardFocused = onCardFocused
        }

        public var body: some View {
            rail
                .environment(\.plozzShowsProgressBars, false)
                .environment(\.plozzShowsUnwatchedEpisodeCount, false)
                .environment(\.plozzWatchStatusIndicator, .hidden)
        }

        @ViewBuilder private var rail: some View {
            if layout == nil || (layout == .featured && !isShowcase) {
                FeaturedMediaRowPresentation(title: title, releaseCards: layout == nil, onBrowse: onSeeAll) { size in
                    ForEach(releases) { release in
                        let control = FeaturedCardControl(
                            item: release.item, size: size, spoilers: spoilers, subtitle: SeriesUpcoming.releaseLine(for: release),
                            release: layout == nil ? release : nil,
                            onFocus: { reportFocus($0, release: release) },
                            onSelect: { navigate?(release.item) }
                        ) { EmptyView() }
                        #if os(iOS)
                        control.artworkNavigation { source in
                            if let navigateArtwork { navigateArtwork(release.item, source) }
                            else { navigate?(release.item) }
                        }
                        .allowsHitTesting(onSeeAll != nil)
                        .id(release.id)
                        #else
                        control
                        #endif
                    }
                    #if os(tvOS)
                    if let onSeeAll {
                        MediaRowBrowseCard(width: size.width, featuredSize: size, onFocus: { onFocusEntered?() }, action: onSeeAll)
                    }
                    #endif
                }
                #if os(tvOS)
                .task(id: focusedRelease) {
                    guard let focusedRelease, let onFocusChange else { return }
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                    onFocusChange(releases.first { $0.id == focusedRelease }?.item)
                }
                #endif
            } else {
                standardRail
            }
        }

        private func reportFocus(_ focused: Bool, release: UpcomingRelease) {
            #if os(tvOS)
            guard isShowcase else { return }
            if focused {
                onCardFocused?(release.item)
                onFocusEntered?()
                focusedRelease = release.id
            } else if focusedRelease == release.id {
                focusedRelease = nil
            }
            #endif
        }

        @ViewBuilder private var standardRail: some View {
            #if os(tvOS)
                MediaRowView(
                    title: title, items: releases.map(\.item), style: posterStyle, spoilerSettings: spoilers,
                    leadingInset: 0, onFocusEntered: onFocusEntered,
                    onFocusChange: onFocusChange, onCardFocused: onCardFocused,
                    onSelect: { navigate?($0) }
                )
                .cardSubtitles { item in
                    releases.first { $0.item.stablePresentationID == item.stablePresentationID }
                        .map { SeriesUpcoming.releaseLine(for: $0) }
                }
                .browsingRow(onSeeAll)
                .transformEnvironment(\.plozzCardCaptionsHidden) { if isShowcase { $0 = true } }
            #elseif os(iOS)
                PlozziOSHomeRailLayout { metrics in
                    PlozziOSMediaSection(
                        title: title, artworkInset: cardStyle == .framed ? metrics.cardInset : 0,
                        reservesBrowseSpace: true, onBrowse: onSeeAll
                    ) {
                        PlozziOSMediaRailScroll {
                            ForEach(releases) { release in
                                MediaArtworkZoomButton(id: release.item.stablePresentationID) { source in
                                    if let navigateArtwork { navigateArtwork(release.item, source) }
                                    else { navigate?(release.item) }
                                } label: {
                                    PosterCardView(
                                        item: release.item, style: posterStyle, spoilerSettings: spoilers,
                                        captionSubtitle: SeriesUpcoming.releaseLine(for: release),
                                        compactCaptionSubtitle: release.compactCaption
                                    ) {}
                                }
                                .buttonStyle(.plain)
                                .allowsHitTesting(onSeeAll != nil)
                                .accessibilityLabel(spoilers.shouldHideText(for: release.item)
                                    ? Text(spoilers.maskedTitle(for: release.item)) : Text(verbatim: release.item.title))
                                .accessibilityValue(Text(SeriesUpcoming.releaseLine(for: release)))
                                .frame(width: metrics.cardSlotWidth(for: posterStyle, cardStyle: cardStyle))
                            }
                        }
                    }
                }
                .environment(\.plozzCardCaptionView, .home)
            #endif
        }
    }

    private extension UpcomingRelease {
        var compactCaption: CompactCardSubtitle {
            let line = SeriesUpcoming.compactReleaseLine(for: self)
            return CompactCardSubtitle(short: Text(line.short), minimum: Text(date, format: line.dateFormat))
        }
    }

    private struct UpcomingReleaseCard: View {
        let release: UpcomingRelease
        var focusRequest: UUID?
        var onFocusRequestHandled: ((UUID) -> Void)?
        @Environment(\.mediaItemNavigator) private var navigate
        #if os(iOS)
            @Environment(\.mediaItemArtworkNavigator) private var navigateArtwork
        #endif

        private var spokenSubtitle: LocalizedStringResource {
            let date = release.date
            let format = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
            let dateFormat = release.datePrecision == .dateAndTime ? format.hour().minute() : format
            if let subtitle = release.subtitle {
                return SeriesUpcoming.releaseDetail(subtitle, date: date, format: dateFormat)
            }
            return "Digital release \(date, format: dateFormat)"
        }

        var body: some View {
            #if os(iOS)
            MediaArtworkZoomButton(id: release.item.stablePresentationID) { source in
                if let navigateArtwork { navigateArtwork(release.item, source) }
                else { navigate?(release.item) }
            } label: { card }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: release.item.title))
            .accessibilityValue(Text(spokenSubtitle))
            #else
            card
            #endif
        }

        private var card: some View {
            PosterCardView(
                item: release.item, style: .poster, captionSubtitle: release.posterSubtitle,
                accessibilitySubtitle: spokenSubtitle,
                focusRequest: focusRequest,
                onFocusRequestHandled: {
                    if let focusRequest { onFocusRequestHandled?(focusRequest) }
                }
            ) { navigate?(release.item) }
            .environment(\.plozzShowsProgressBars, false)
            .environment(\.plozzShowsUnwatchedEpisodeCount, false)
            .environment(\.plozzWatchStatusIndicator, .hidden)
        }
    }

    struct UpcomingCalendar: View {
        @Binding var selectedDay: Date
        let interval: DateInterval
        var dismissesOnSelection = true
        @Environment(\.dismiss) private var dismiss
        @Environment(\.themePalette) private var palette
        @State private var month: Date = Date()

        var body: some View {
            #if os(tvOS)
                let calendar = Calendar.current
                let start = calendar.dateInterval(of: .month, for: month)!.start
                let dayCount = calendar.range(of: .day, in: .month, for: month)!.count
                let offset = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
                VStack(spacing: 24) {
                    HStack {
                        calendarControl(
                            Button("Previous month", systemImage: "chevron.left") {
                                month = calendar.date(byAdding: .month, value: -1, to: month)!
                            }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("upcoming.calendar.previous")
                            .disabled(start <= interval.start)
                        )
                        Text(month, format: .dateTime.month(.wide).year())
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .frame(maxWidth: .infinity)
                            .layoutPriority(1)
                            .accessibilityIdentifier("upcoming.calendar.month")
                        calendarControl(
                            Button("Next month", systemImage: "chevron.right") {
                                month = calendar.date(byAdding: .month, value: 1, to: month)!
                            }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("upcoming.calendar.next")
                            .disabled(calendar.date(byAdding: .month, value: 1, to: start)! >= interval.end)
                        )
                    }
                    Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                        GridRow {
                            ForEach(0..<7, id: \.self) { index in
                                Text(
                                    verbatim: calendar.shortStandaloneWeekdaySymbols[
                                        (calendar.firstWeekday - 1 + index) % 7]
                                )
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        ForEach(0..<((offset + dayCount + 6) / 7), id: \.self) { week in
                            GridRow {
                                ForEach(0..<7, id: \.self) { weekday in
                                    let index = week * 7 + weekday - offset
                                    if index >= 0, index < dayCount {
                                        calendarCell(calendar.date(byAdding: .day, value: index, to: start)!)
                                    } else {
                                        Color.clear.frame(width: 104, height: 66)
                                    }
                                }
                            }
                        }
                    }
                    Button("Cancel") { dismiss() }
                }
                .plozzActionButton(role: .secondary)
                .frame(width: 7 * 104 + 6 * 16)
                .padding(48)
                .onAppear { month = selectedDay }
            #else
                DatePicker(
                    "Date", selection: $selectedDay,
                    in: interval.start...interval.end.addingTimeInterval(-1),
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .labelsHidden()
                // A toolbar popover otherwise proposes the button's narrow width.
                .frame(width: 320)
                .fixedSize(horizontal: false, vertical: true)
                .padding([.top, .bottom, .trailing], 16)
                .padding(.leading, dismissesOnSelection ? 16 : 0)
                .accessibilityIdentifier("upcoming.calendar.picker")
                .onChange(of: selectedDay) { _, _ in
                    if dismissesOnSelection { dismiss() }
                }
            #endif
        }

        #if os(tvOS)
        private func calendarCell(_ day: Date) -> some View {
            let calendar = Calendar.current
            return calendarControl(dayButton(day))
                .modifier(UpcomingDateSelectionBackground(
                    isSelected: calendar.isDate(day, inSameDayAs: selectedDay)
                ))
                .disabled(day < interval.start || day >= interval.end)
                .accessibilityAddTraits(calendar.isDate(day, inSameDayAs: selectedDay) ? .isSelected : [])
                .accessibilityLabel(Text(day, format: .dateTime.weekday().month().day()))
                .accessibilityValue(calendar.isDateInToday(day) ? Text("Today") : Text(verbatim: ""))
                .accessibilityIdentifier("upcoming.calendar.day.\(calendar.component(.day, from: day))")
        }

        @ViewBuilder
        private func calendarControl(_ control: some View) -> some View {
            if #available(tvOS 26.0, *) {
                control
                    .buttonSizing(.flexible)
                    .frame(width: 104, height: 66)
            } else {
                control.frame(width: 104, height: 66)
            }
        }

        private func dayButton(_ day: Date) -> some View {
            let isToday = Calendar.current.isDateInToday(day)
            return Button {
                selectedDay = day
                dismiss()
            } label: {
                Text(day, format: .dateTime.day())
                    .font(.body)
                    .fontWeight(isToday ? .bold : .regular)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 40, height: 32)
                    .overlay(alignment: .bottom) {
                        if isToday {
                            Circle().fill()
                                .frame(width: 5, height: 5)
                                .offset(y: 7)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
            .buttonBorderShape(.roundedRectangle(radius: 16))
            .plozzActionButton(role: .secondary)
            .tint(palette.primaryText)
        }
        #endif
    }
#endif
