#if os(macOS)
import CoreModels
import HomeBrowseKit
import SharedRendering
import SwiftUI

/// The connected requests service supplies the viewer identity and its bound lookup together.
struct MacHomeReleaseRequests {
    let identity: SeerRequestIdentity
    let revision: UUID
    let serverURL: String
    let titles: @MainActor @Sendable (String) async throws -> [MediaItem]
}

extension MacLibrary {
    private var releaseAccounts: [ResolvedAccount] {
        ([self] + additional).filter { $0.active && $0.provider.kind != .subsonic }.map(\.resolvedAccount)
    }

    var releaseScope: String {
        releaseScope(forCache: false)
    }

    private func releaseScope(forCache: Bool) -> String {
        let requests = hero.allowsDiscovery ? releaseRequests : nil
        let key = UpcomingFeedLoader.scopeKey(
            profileID: profileID, accounts: releaseAccounts, requestIdentity: requests?.identity ?? .admin,
            connectionRevision: forCache ? nil : requests?.revision, language: (viewer.appLanguage.locale ?? .current).identifier,
            regionCode: Locale.current.region?.identifier, requestServerURL: requests?.serverURL
        )
        return (hero.allowsDiscovery ? "adult:" : "restricted:") + key
    }

    var homeReleases: UpcomingHomeReleases {
        guard active, upcoming.scopeKey == releaseScope else { return .init([]) }
        return upcoming.homeReleases(continuingEpisodes: home.isGlobalRowEnabled(.continueWatching) ? continuing : [])
    }

    func nextReleaseBoundary(after date: Date) -> Date? {
        let visibility = home.visibility
        let choices = (HomeRowChoice.shared.filter(\.id.isUpcoming) + visibility.upcomingCopies)
            .filter(visibility.isHomeRowVisible)
        guard active, upcoming.scopeKey == releaseScope else { return nil }
        let releases = upcoming.homeReleases(continuingEpisodes: home.isGlobalRowEnabled(.continueWatching) ? continuing : [],
                                             now: date)
        let airTime = choices.compactMap {
            releases.nextEpisodeBoundary(after: date, including: visibility.upcomingCategories(for: $0.id))
        }.min()
        let tomorrow = Calendar.current.dateInterval(of: .day, for: date)?.end
        return [airTime, tomorrow].compactMap { $0 }.min()
    }

    func upcomingValidity(scope: String, accounts: [ResolvedAccount]) -> @MainActor @Sendable () -> Bool {
        // The loader checks twice per title. Reopening the whole household's
        // credential vault here serializes every concurrent lookup on the UI thread.
        return { [weak self] in
            guard let self, active, releaseScope == scope else { return false }
            return accounts.allSatisfy { self.source($0.account.id)?.authorized == true }
        }
    }

    func refreshUpcoming(force: Bool = false) async {
        let scope = releaseScope
        let accounts = releaseAccounts
        let requests = hero.allowsDiscovery ? releaseRequests : nil
        let language = (viewer.appLanguage.locale ?? .current).identifier
        let region = Locale.current.region?.identifier
        let current = upcomingValidity(scope: scope, accounts: accounts)
        let providers = Dictionary(uniqueKeysWithValues: accounts.map { ($0.account.id, $0.provider) })
        await upcoming.refresh(
            scope: scope, namespace: viewer.namespace, force: force,
            cacheScope: feeds.cacheDirectory == nil ? nil : releaseScope(forCache: true),
            rehydrate: { items in items.map { $0.restoringArtwork(using: providers) } },
            isCurrent: current
        ) { [weak self] progress in
            guard let self, await current() else { throw CancellationError() }
            let saved: [MediaItem]
            let failures: Int
            do {
                let watchlist = try await self.hasWatchlist ? self.combinedWatchlist() : nil
                saved = watchlist?.value ?? []
                failures = watchlist?.failures.count ?? 0
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard await current() else { throw CancellationError() }
                saved = []
                failures = 1
            }
            guard await current() else { throw CancellationError() }
            var result = try await UpcomingFeedLoader.load(
                accounts: accounts, watchlist: saved, regionCode: region,
                interval: UpcomingFeedLoader.window(),
                requestedTitles: {
                    guard let requests else { return [] }
                    guard await current() else { throw CancellationError() }
                    return try await requests.titles(language)
                }, isCurrent: current, onProgress: progress
            )
            result.failedSourceCount += failures
            return result
        }
    }
}

struct MacHomeReleaseLifecycle: ViewModifier {
    let library: MacLibrary
    @Environment(MacSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var checkedThrough = Date()

    private struct Request: Equatable {
        let scope: String
        let refresh: Int
        let revision: UUID
    }

    func body(content: Content) -> some View {
        let model = library.upcoming
        let enabled = library.active && library.loaded && session.library === library
            && session.unlockRequest == nil && !session.switchingProfile
        let request = enabled ? Request(scope: library.releaseScope, refresh: model.refreshRevision,
                                        revision: library.revision) : nil
        let boundary = enabled ? library.nextReleaseBoundary(after: checkedThrough) : nil
        content
            .task(id: request) {
                guard let request else { model.invalidate(); return }
                let needsConfirmation = library.home.isGlobalRowEnabled(.upcoming)
                    && (model.scopeKey != request.scope || model.confirmedReleases == nil) && session.homeWidgetScope != nil
                await library.refreshUpcoming(force: needsConfirmation)
                guard !Task.isCancelled, library.active, model.scopeKey == request.scope else { return }
                library.feeds.releaseRevision = UUID()
            }
            .task(id: boundary) {
                guard let boundary else { return }
                do { try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, enabled, library.active else { return }
                checkedThrough = .now
                library.revision = UUID()
                model.refreshIfStale()
            }
            .onChange(of: phase) { _, phase in
                if phase == .active && enabled { model.refreshIfStale() }
            }
            .onChange(of: model.hiddenTitles) { library.feeds.releaseRevision = UUID() }
    }
}

struct MacUpcomingRail: View {
    let library: MacLibrary
    let source: HomePresentationRow.Source?
    let name: String?
    let appearance: HomeRowAppearance

    var body: some View {
        let width = appearance.style?.macWidth ?? FeaturedArtwork.releaseDesktopWidth
        if case .releases(let releases) = source {
            MacCardRail(title: Text("Upcoming"), customTitle: name, preferredWidth: width, browse: .page(.upcoming)) { width in
                ForEach(releases) { release in
                    MacUpcomingLink(release: release, library: library, appearance: appearance).frame(width: width)
                }
            }
        } else if library.upcoming.isLoading {
            let card = appearance.style.map {
                MacPosterSkeleton(style: $0, titleLogo: appearance.titleLogo, showsSubtitle: true)
            } ?? MacPosterSkeleton(layout: .artwork(aspect: 1 / FeaturedArtwork.releaseHeightRatio))
            MacCardRail(title: Text("Upcoming"), customTitle: name, preferredWidth: width, loadingCard: card) { _ in EmptyView() }
        }
    }
}

struct MacUpcomingCard: View {
    let release: UpcomingRelease
    let appearance: HomeRowAppearance
    @Environment(MacSession.self) private var session

    var body: some View {
        let item = release.item
        let line = SeriesUpcoming.releaseLine(for: release)
        Group {
            switch appearance.style {
            case nil:
                MacReleaseArtwork(release: release)
            case .featured:
                MacCardFace(item: item, style: .featured, titleLogo: appearance.titleLogo,
                            showsStatus: false, featuredSubtitle: line)
            case let .some(style):
                let captions = session.viewer?.cards.captions ?? .default
                let labels = captions.showsLabels(in: .home, hasArtworkTitle: style == .landscape && appearance.titleLogo == .on)
                VStack(alignment: .leading, spacing: 8) {
                    MacCardFace(item: item, style: style, titleLogo: appearance.titleLogo, showsCaption: labels, showsStatus: false)
                    if labels {
                        item.posterCaptionText(spoilerSettings: session.spoilers).font(.headline).lineLimit(1)
                        let compact = SeriesUpcoming.compactReleaseLine(for: release)
                        ViewThatFits(in: .horizontal) {
                            Text(line).fixedSize()
                            Text(compact.short).fixedSize()
                            Text(release.date, format: compact.dateFormat)
                        }
                        .lineLimit(1).foregroundStyle(.secondary)
                    }
                }
                .macCardPresentation(session.viewer?.cards.style ?? .default)
            }
        }
        .environment(\.plozzShowsProgressBars, false)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: session.spoilers.title(for: item)))
        .accessibilityValue(Text(line))
    }
}

private struct MacReleaseArtwork: View {
    let release: UpcomingRelease
    var aspect = 1 / FeaturedArtwork.releaseHeightRatio
    var showsDate = true
    @Environment(MacSession.self) private var session
    @Environment(\.macReduceTransparency) private var reduceTransparency
    @Environment(\.macCardScale) private var scale
    @ScaledMetric(relativeTo: .subheadline) private var baseSize: CGFloat = 15

    var body: some View {
        let item = release.item
        let spoilers = session.spoilers
        let pictures = spoilers.shouldHideThumbnail(for: item) ? item.protectedSeriesArtworkReferences()
            : item.artworkReferences(for: .homeHero) + item.artworkReferences(for: .poster)
        let fontSize = (baseSize * scale).rounded()
        Rectangle().fill(.black)
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let size = proxy.size
                    ZStack(alignment: .bottomLeading) {
                        MacPreferredArtwork(item: item, area: .homeRows, placements: [.homeHero, .poster],
                                            local: pictures.uniqueArtwork) { candidates in
                            MacArtwork(candidates: candidates, fadeIn: true) { image, _, unavailable in
                                if let image {
                                    FeaturedArtwork.releasePicture(Image(decorative: image, scale: 1),
                                        aspect: FeaturedArtwork.releaseAspect(in: size), reduceTransparency: reduceTransparency)
                                } else if unavailable {
                                    MediaArtworkPlaceholder(tint: .white, glyphSize: size.width * 0.12,
                                                            symbol: .init(for: item), cornerRadius: CardGeometry.radius)
                                } else { MediaArtworkSkeleton() }
                            }
                        }.frame(width: size.width, height: size.height)
                        FeaturedArtwork.scrim(height: size.height).opacity(ContinueWatchingCardShape.scrimDepth)
                        ReleaseCardCaption(width: size.width, cue: release.cardCue, fontSize: fontSize, inset: 12 * scale) {
                            let logos = spoilers.shouldHideText(for: item) ? [] : item.artworkReferences(for: .logo)
                            MacArtwork(candidates: logos, fadeIn: true) { logo, _, _ in
                                if let logo {
                                    Image(decorative: logo, scale: 1).resizable().scaledToFit()
                                        .frame(maxWidth: size.width * 0.55, maxHeight: size.height * 0.26, alignment: .bottomLeading)
                                        .shadow(color: .black.opacity(0.5), radius: 3)
                                } else {
                                    Text(verbatim: spoilers.title(for: item)).font(.system(size: fontSize, weight: .bold))
                                        .lineLimit(2)
                                }
                            }
                        } stamp: {
                            if showsDate {
                                ReleaseDayMark(date: release.date, referenceDate: .now, baseSize: fontSize)
                            } else if release.datePrecision == .dateAndTime {
                                Text(release.date, format: .dateTime.hour().minute())
                                    .font(.system(size: fontSize, weight: .medium))
                            }
                        }
                        .foregroundStyle(.white)
                    }
                }
            }
            .clipShape(CardGeometry.card)
            .environment(\.colorScheme, .dark)
    }
}

struct MacUpcomingLink: View {
    let release: UpcomingRelease
    let library: MacLibrary
    let appearance: HomeRowAppearance

    var body: some View {
        NavigationLink(value: MacTitleRoute(item: release.item)) {
            MacUpcomingCard(release: release, appearance: appearance)
        }
        .modifier(MacBrowseCardInteraction())
        .contextMenu {
            MacTitleMenuAction(item: release.item) {
                library.active && library.upcoming.scopeKey == library.releaseScope
            }
            Button("Hide title", systemImage: "eye.slash") {
                guard library.active, library.upcoming.scopeKey == library.releaseScope else { return }
                library.upcoming.hide(release)
            }
        }
    }
}

struct MacUpcomingPage: View {
    let library: MacLibrary
    @Environment(\.macCardScale) private var scale
    @Environment(\.calendar) private var calendar
    @Environment(MacSession.self) private var session
    @State private var day = Date()
    @State private var positioned = false
    #if DEBUG
    @Environment(\.macBrowserPath) private var path
    private var timeline: Bool { library.upcoming.layout == .timeline }
    #else
    private let timeline = true
    #endif

    var body: some View {
        @Bindable var model = library.upcoming
        let interval = UpcomingFeedLoader.window()
        let visible = model.visibleReleases
        let groups = Dictionary(grouping: visible) { calendar.startOfDay(for: $0.date) }
        if session.library === library, session.unlockRequest == nil, library.active, model.scopeKey == library.releaseScope {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                        MacPageHeader(Text("Upcoming")) {
                            #if DEBUG
                            Picker("View", selection: $model.layout) {
                                Text("Timeline").tag(UpcomingFeedModel.Layout.timeline)
                                Text("Week").tag(UpcomingFeedModel.Layout.week)
                                Text("Month").tag(UpcomingFeedModel.Layout.month)
                            }.labelsHidden().pickerStyle(.segmented).fixedSize()
                            #endif
                            if timeline {
                                DatePicker("Date", selection: $day, in: interval.start...interval.end.addingTimeInterval(-1),
                                           displayedComponents: .date).labelsHidden()
                                Button("Today") { day = .now }
                            }
                            Menu("Filters") {
                                Picker("Media", selection: $model.filters.mediaType) {
                                    ForEach(UpcomingFilters.MediaType.allCases, id: \.self) { Text($0.title).tag($0) }
                                }
                                ForEach(UpcomingInterest.allCases, id: \.self) { interest in
                                    Toggle(isOn: Binding(get: { model.filters.interests.contains(interest) }, set: {
                                        if $0 { model.filters.interests.insert(interest) }
                                        else { model.filters.interests.remove(interest) }
                                    })) { Text(interest.title) }
                                }
                                Toggle("Premieres only", isOn: $model.filters.premieresOnly)
                                Toggle("Hide watched movies", isOn: $model.filters.hideWatchedMovies)
                                Button("Clear Filters") { model.filters = .init() }
                            }.fixedSize()
                            if !model.hiddenTitles.isEmpty {
                                Button("Restore hidden titles") { model.restoreHiddenTitles() }
                            }
                        }
                        if groups.isEmpty {
                            if model.isLoading {
                                ProgressView("Updating releases").frame(maxWidth: .infinity, minHeight: 240)
                            } else if !model.releases.isEmpty {
                                ContentUnavailableView {
                                    Label("No matching releases", systemImage: "line.3.horizontal.decrease")
                                } actions: {
                                    if model.filters != UpcomingFilters() {
                                        Button("Reset filters") { model.filters = .init() }
                                    }
                                }
                            } else if model.failedSourceCount == 0 {
                                ContentUnavailableView(
                                    "Nothing upcoming yet", systemImage: "calendar",
                                    description: library.hero.allowsDiscovery && library.releaseRequests != nil
                                        ? Text("Shows and movies you watch, watchlist, or request appear here.")
                                        : Text("Shows and movies you watch or watchlist appear here.")
                                )
                            }
                        }
                        #if DEBUG
                        if !timeline && !groups.isEmpty {
                            UpcomingCalendarPrototype(
                                period: UpcomingPeriod(selected: calendar.startOfDay(for: day), month: model.layout == .month,
                                                       interval: interval, calendar: calendar),
                                releases: visible,
                                selected: Binding(get: { calendar.startOfDay(for: day) }, set: { day = $0 }),
                                navigate: { path?.wrappedValue.append(MacTitleRoute(item: $0)) },
                                hide: { release in
                                    guard library.active, model.scopeKey == library.releaseScope else { return }
                                    model.hide(release)
                                },
                                droppedShows: model.droppedShows,
                                canChange: { library.active && model.scopeKey == library.releaseScope }
                            ) { release, _ in
                                MacCardFace(item: release.item, style: .poster,
                                            titleLogo: .off, showsCaption: false, showsStatus: false)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } hero: { release, size in
                                MacReleaseArtwork(release: release, aspect: size.width / max(1, size.height), showsDate: false)
                            } card: { release, width in
                                Button { path?.wrappedValue.append(MacTitleRoute(item: release.item)) } label: {
                                    MacCardFace(item: release.item, style: .poster, titleLogo: .off)
                                }
                                .buttonStyle(.plain)
                                .frame(width: width)
                            } status: { EmptyView() }
                            .containerRelativeFrame(.vertical) { height, _ in max(420, height - 110) }
                            .padding(.horizontal, MacPageLayout.inset)
                        }
                        #endif
                        ForEach(timeline ? groups.keys.sorted() : [], id: \.self) { date in
                            VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
                                Text(date, format: .dateTime.weekday(.wide).month(.wide).day()).macRailHeading()
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150 * scale), spacing: 16 * scale)],
                                          spacing: 20 * scale) {
                                    ForEach(groups[date] ?? []) { release in
                                        MacUpcomingLink(release: release, library: library, appearance: .init(style: .poster))
                                    }
                                }
                            }.padding(.horizontal, MacPageLayout.inset).id(date)
                        }
                        if model.failedSourceCount > 0 {
                            MacUpcomingFailure(model: model).padding(.horizontal, MacPageLayout.inset)
                        }
                    }.padding(.vertical, MacPageLayout.verticalInset)
                }
                .onChange(of: !groups.isEmpty && !model.isLoading, initial: true) { _, hasDates in
                    guard timeline, hasDates, !positioned else { return }
                    positioned = true
                    let today = calendar.startOfDay(for: .now)
                    if let first = groups.keys.filter({ $0 >= today }).min(),
                       groups.keys.contains(where: { $0 < today }) {
                        proxy.scrollTo(first, anchor: .top)
                    }
                }
                .onChange(of: day) {
                    guard timeline else { return }
                    let dates = groups.keys.sorted()
                    if let target = dates.first(where: { $0 >= calendar.startOfDay(for: day) }) ?? dates.last {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
        } else if session.library === library && library.active && session.unlockRequest == nil {
            ProgressView("Updating releases")
        } else {
            ContentUnavailableView("Row unavailable", systemImage: "calendar")
        }
    }
}

struct MacUpcomingFailure: View {
    let model: UpcomingFeedModel
    var body: some View {
        HStack {
            Text("Some release dates couldn’t load.")
            Button("Retry") { model.refreshRevision += 1 }.disabled(model.isLoading)
        }
    }
}
#endif
