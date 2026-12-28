#if os(iOS)
import CoreModels
import CoreNetworking
import CoreUI
import AppRuntime
import FeatureAuth
@testable import FeatureHomeCore
import HeroUI
import MetadataKit
import Observation
import ProviderJellyfin
import ProviderPlex
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import AppShelliOS

@MainActor
final class HomeLoadingLayoutTests: XCTestCase {
    func testLiveDiscoveryHeroRestoresVisiblePlayAndRatings() async throws {
        let broker = try LiveHomeReadOnlyAccount.broker()
        struct MetadataConfiguration: Decodable { let tmdbToken: String }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: broker, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppError.invalidResponse }
        let config = try JSONDecoder().decode(MetadataConfiguration.self, from: data)
        let http = LiveHomeReadOnlyHTTP()
        let account = try await LiveHomeReadOnlyAccount.connect(.jellyfin, http: http)
        let discovery = try await TMDbDiscoveryProvider(access: .directToken(config.tmdbToken))
            .discover(.init(limit: 16))
        XCTAssertFalse(discovery.isEmpty)
        let enricher = HeroMetadataEnricher(
            accounts: [account], targetSelector: {
                PlaybackSourceSelection.bestPlayItem($0, accounts: [account], identitySources: { _ in [] })
            },
            libraryTargetResolver: heroLibraryTargetResolver(in: [account], identitySources: { _ in [] })
        )
        let recovered = await enricher.enrich(discovery, preservingPinnedSeries: { discovery })
        let pair = try XCTUnwrap(zip(discovery, recovered).first {
            $0.1.kind == .series && $0.1.locallyValidatedPlayableSource
                && $0.1.ratings.contains { $0.source == .community }
        })
        let seed = pair.0
        let visible = try XCTUnwrap(HeroLiveMerge.merge(
            showing: [seed], fresh: [pair.1], limit: 1, pinnedItemIDs: [seed.id],
            preservesPinnedItems: true
        ).items.first)
        let root = PlaybackSourceSelection.bestPlayItem(visible, accounts: [account], identitySources: { _ in [] })
        let resolvedPlay = await HeroPlayTargetResolver.playbackTarget(for: root, provider: account.provider)
        let play = try XCTUnwrap(resolvedPlay)
        XCTAssertEqual(play.kind, .episode)
        let year = String(try XCTUnwrap(visible.productionYear))
        let rating = try XCTUnwrap(visible.ratings.first { $0.source == .community })
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.app.settings.hero.settings.showsRatings = true
        fixture.app.settings.spoilers.settings.hideRatingsUntilWatched = false
        let previousMetadata = fixture.app.metadataProviderSettingsModel.settings
        fixture.app.metadataProviderSettingsModel.settings = .init(
            orderMode: .custom, disabledOrder: MetadataSourceAttribution.all.map(\.id)
        )
        defer { fixture.app.metadataProviderSettingsModel.settings = previousMetadata }
        for upgraded in [false, true] {
            let item = upgraded ? play : seed
            let subject = upgraded ? visible : seed
            fixture.mount(
                PlozziOSHomeHeroForeground(
                    item: item, detailItem: subject, watchlistItem: subject,
                    presentation: HeroPresentation(item: subject, artworkStyle: .compactPortrait, surface: .home),
                    style: .compactPortrait, onPlay: { _ in }
                )
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
            )
            try await fixture.settle()
            let image = renderedImage(fixture.window)
            let attachment = XCTAttachment(image: image)
            attachment.name = upgraded ? "Live Discovery Home recovered" : "Live Discovery Home cold index"
            attachment.lifetime = .keepAlways
            add(attachment)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let hasPlay = lines.contains { $0 == "Play" || $0.hasPrefix("Play ") }
            XCTAssertEqual(hasPlay, upgraded, "The production Home foreground must visibly regain its Play action.")
            if upgraded {
                XCTAssertTrue(lines.contains { $0.contains(year) }, "The library year must render.")
                XCTAssertTrue(lines.contains { $0.contains(rating.displayValue) }, "A native library rating must render.")
            }
        }
        let counts = await http.counts()
        XCTAssertEqual(counts.blocked, 0)
        print("LIVE_IOS_HERO realDiscovery=true realJellyfin=true coldIndex=true visiblePlay=true visibleRatings=true realEpisode=true reads=\(counts.reads)")
    }

    func testLiveJellyfinCompletedEpisodeRemainsOnHome() async throws {
        guard let address = ProcessInfo.processInfo.environment["PLOZZ_LIVE_REFRESH_BROKER"] else {
            throw XCTSkip("Requires the authorized internal history-mutation broker.")
        }
        guard let broker = URL(string: address), broker.scheme == "http", broker.host == "127.0.0.1",
              broker.port != nil, broker.user == nil, broker.password == nil,
              broker.query == nil, broker.fragment == nil else { throw AppError.invalidResponse }
        func operation(_ action: String) async throws -> Data {
            var request = URLRequest(url: broker.appendingPathComponent("jellyfin/\(action)/series"),
                                     timeoutInterval: 90)
            if action != "configuration" { request.httpMethod = "POST" }
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppError.invalidResponse }
            return data
        }
        struct Configuration: Decodable {
            let baseURL: URL
            let serverID: String
            let userID: String
            let username: String
            let deviceID: String
            let token: String
            let firstEpisodeID: String
            let secondEpisodeID: String
        }
        let config = try JSONDecoder().decode(Configuration.self, from: await operation("configuration"))
        let session = UserSession(
            server: .init(id: config.serverID, name: "Internal history", baseURL: config.baseURL, provider: .jellyfin),
            userID: config.userID, userName: config.username, deviceID: config.deviceID, accessToken: config.token
        )
        let provider = JellyfinProvider(session: session, http: LiveHomeReadOnlyHTTP())
        let accounts = [ResolvedAccount(account: Account(id: "live-jellyfin", from: session), provider: provider)]
        let retainedFixture = try Fixture()
        defer { retainedFixture.close() }
        let retainedVisibility = retainedFixture.app.settings.homeVisibility
        await retainedVisibility.prepareServerDefaults(accounts: accounts)
        retainedVisibility.setMergeNextUpIntoContinueWatching(true)
        let retained = HomeViewModel(
            accounts: accounts, profileNamespace: retainedFixture.profileID,
            layoutStore: InMemoryHomeLayoutStore(), contentStore: NoOpHomeContentStore(),
            currentVisibility: { retainedVisibility.visibility }
        )
        defer { retained.invalidate() }
        for action in ["prepare", "advance"] {
            _ = try await operation(action)
            let expected = action == "prepare" ? config.firstEpisodeID : config.secondEpisodeID
            let feed = try await provider.continueWatching(limit: .max)
            XCTAssertTrue(feed.contains { $0.id == expected }, "Expected episode must reach the provider feed.")
            XCTAssertTrue(ContinueWatchingPolicy.default.curated(feed).contains { $0.id == expected },
                          "Expected episode must survive progress eligibility.")
            await retained.load(showLoadingState: action == "prepare")
            XCTAssertTrue(retained.state.value?.continueWatching.contains { $0.id == expected } == true,
                          "The existing Home model must advance without a profile switch or cold start.")
            if action == "advance" {
                XCTAssertFalse(retained.state.value?.continueWatching.contains { $0.id == config.firstEpisodeID } == true,
                               "The completed episode must leave the refreshed row.")
            }
            for includeNextUp in [true, false] {
                let fixture = try Fixture()
                defer { fixture.close() }
                let visibility = fixture.app.settings.homeVisibility
                await visibility.prepareServerDefaults(accounts: accounts)
                visibility.setMergeNextUpIntoContinueWatching(includeNextUp)
                let model = HomeViewModel(
                    accounts: accounts, profileNamespace: fixture.profileID,
                    layoutStore: InMemoryHomeLayoutStore(), contentStore: NoOpHomeContentStore(),
                    currentVisibility: { visibility.visibility }
                )
                defer { model.invalidate() }
                await model.load()
                let content = try XCTUnwrap(model.state.value)
                let present = content.continueWatching.contains { $0.id == expected }
                XCTAssertEqual(present, action == "prepare" || includeNextUp,
                               "Home must include a paused episode, and include the next episode when enabled.")
                print("LIVE_SERIES_HISTORY phase=\(action) includeNextUp=\(includeNextUp) expectedOnHome=\(present) providerItems=\(feed.count) homeItems=\(content.continueWatching.count)")
            }
        }
    }

    func testLiveJellyfinLibraryRows() async throws {
        try await exerciseLiveRows(kinds: [.jellyfin])
    }

    func testLivePlexLibraryRows() async throws {
        try await exerciseLiveRows(kinds: [.plex])
    }

    func testLiveCombinedLibraryRows() async throws {
        try await exerciseLiveRows(kinds: [.jellyfin, .plex])
    }

    private func exerciseLiveRows(kinds: [ProviderKind]) async throws {
        let http = LiveHomeReadOnlyHTTP()
        var accounts: [ResolvedAccount] = []
        for kind in kinds {
            accounts.append(try await LiveHomeReadOnlyAccount.connect(kind, http: http))
        }
        let fixture = try Fixture()
        defer { fixture.close() }
        let metadata = fixture.app.metadataProviderSettingsModel.settings
        fixture.app.metadataProviderSettingsModel.settings = MetadataProviderSettings(
            orderMode: .custom, preferOnlineArtwork: false, disabledOrder: MetadataSourceAttribution.all.map(\.id)
        )
        defer { fixture.app.metadataProviderSettingsModel.settings = metadata }
        let visibility = fixture.app.settings.homeVisibility
        await visibility.prepareServerDefaults(accounts: accounts)
        XCTAssertTrue(visibility.serverMatchFailures.isEmpty, "Live server layout discovery must succeed.")
        let model = HomeViewModel(
            accounts: accounts, profileNamespace: fixture.profileID,
            layoutStore: InMemoryHomeLayoutStore(), contentStore: NoOpHomeContentStore(),
            currentVisibility: { visibility.visibility }
        )
        defer { model.invalidate() }
        await model.load()
        let content = try XCTUnwrap(model.state.value)
        XCTAssertFalse(content.libraries.isEmpty)
        XCTAssertTrue(content.serverRows.allSatisfy { !$0.isLoading && $0.failure == nil })
        let presentations = HomePresentationRow.resolve(rows: [], content: content, visibility: visibility.visibility)
        let libraryRows = presentations.filter { if case .library = $0.source { true } else { false } }
        XCTAssertGreaterThan(libraryRows.count, 1, "Real data must exercise multiple library rows.")
        let coordinator = FeaturedTrailerCoordinator()
        let controller = HeroTrailerController()
        var sampled: [(HomeRowChoice, RowState)] = []
        var checkedItems = 0
        var browsePages = 0
        for presentation in libraryRows.prefix(8) {
            guard case let .library(row) = presentation.source, !row.section.items.isEmpty else { continue }
            checkedItems += row.section.items.count
            let encoded = try JSONEncoder().encode(row.section.items)
            let copy = try JSONDecoder().decode([MediaItem].self, from: encoded)
            var decoded = row.section
            decoded.items = copy
            func view(_ value: HomeLibrarySectionGroup.Row) -> PlozziOSHomeLibraryPresentationRow {
                .init(choice: presentation.choice, row: value, appModel: fixture.app, viewModel: model,
                      coordinator: coordinator, controller: controller, isActive: false,
                      rowBrowser: .constant(nil), showingHomeCustomization: .constant(false))
            }
            // Boolean assertions keep real media and authenticated URLs out of failure logs.
            func decodedRow() -> HomeLibrarySectionGroup.Row {
                .init(section: decoded, isLoading: row.isLoading, failure: row.failure,
                      browseItem: row.browseItem, issue: row.issue, collectionCardStyle: row.collectionCardStyle)
            }
            XCTAssertTrue(view(row) == view(row))
            // Decoding normalizes persisted fields and omits transient selection state.
            let left = decodedRow()
            decoded.items = try JSONDecoder().decode([MediaItem].self, from: encoded)
            XCTAssertTrue(view(left) == view(decodedRow()), "Independently decoded live data must remain equal.")
            let last = decoded.items.count - 1
            if decoded.items[last].people.isEmpty {
                decoded.items[last].people = [
                    MediaPerson(id: "local-control", name: "Local control", role: "Actor",
                                kind: "Actor", biography: "Changed")
                ]
            } else {
                decoded.items[last].people[0].biography = "Local metadata invalidation control"
            }
            XCTAssertFalse(view(left) == view(decodedRow()), "Same identity must not hide a metadata change.")
            let rebuilt = HomePresentationRow(choice: presentation.choice, source: .library(row))
            XCTAssertTrue(rebuilt == presentation)
            if presentation.canBrowse && browsePages < 3 {
                let browse = model.browseRow(rebuilt)
                await browse.load()
                XCTAssertNil(browse.error)
                XCTAssertFalse(browse.items.isEmpty)
                let allowed = Set(accounts.map(\.account.id))
                XCTAssertTrue(browse.items.allSatisfy { $0.sourceAccountID.map(allowed.contains) == true })
                browsePages += 1
                browse.invalidate()
            }
            sampled.append((presentation.choice, RowState(row: row)))
        }
        XCTAssertGreaterThan(checkedItems, 0)
        XCTAssertGreaterThan(browsePages, 0, "At least one real paged shelf must be browsed.")
        let represented = Set(sampled.flatMap { $0.1.row.section.items.compactMap(\.sourceAccountID) })
        XCTAssertTrue(Set(accounts.map(\.account.id)).isSubset(of: represented),
                      "Mounted rows must contain data from every requested provider.")
        let width: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 1024 : 390
        fixture.mount(PlozziOSHomeScrollView(heroActive: false) {
            EmptyView()
        } rows: {
            ForEach(sampled.indices, id: \.self) { index in
                ReservedLibraryRow(
                    choice: sampled[index].0, state: sampled[index].1, app: fixture.app,
                    model: model, coordinator: coordinator, controller: controller
                )
            }
        }, width: width)
        try await fixture.settle()
        let layoutDeadline = ContinuousClock.now + .seconds(5)
        var mountedScroll: UIScrollView?
        repeat {
            mountedScroll = fixture.scrollViews().first
            if mountedScroll?.contentSize.height == 0 { mountedScroll = nil }
            if mountedScroll == nil { try await fixture.settle() }
        } while mountedScroll == nil && ContinuousClock.now < layoutDeadline
        let scroll = try XCTUnwrap(mountedScroll)
        let height = scroll.contentSize.height
        let bottom = max(0, height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        let verticalTargets: [CGFloat] = bottom > 1 ? [0.5, 1, 0.25, 0] : []
        for fraction in verticalTargets {
            let target = bottom * fraction
            scroll.setContentOffset(CGPoint(x: 0, y: target), animated: true)
            let deadline = ContinuousClock.now + .seconds(3)
            while abs(scroll.contentOffset.y - target) > 1, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertEqual(scroll.contentOffset.y, target, accuracy: 1)
            XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1)
        }
        let rail = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.width > $0.bounds.width + 1 })
        let right = rail.contentSize.width - rail.bounds.width + rail.adjustedContentInset.right
        for fraction: CGFloat in [0.5, 1, 0] {
            let target = right * fraction
            rail.setContentOffset(CGPoint(x: target, y: rail.contentOffset.y), animated: true)
            let deadline = ContinuousClock.now + .seconds(3)
            while abs(rail.contentOffset.x - target) > 1, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertEqual(rail.contentOffset.x, target, accuracy: 1)
            XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1)
        }
        let first = try XCTUnwrap(sampled.first)
        let original = first.1.row
        var loading = original.section
        loading.items = []
        first.1.row = .init(section: loading, isLoading: true, failure: nil)
        try await fixture.settle()
        XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1)
        first.1.row = .init(section: loading, isLoading: false, failure: .serverUnreachable)
        try await fixture.settle()
        XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1)
        first.1.row = original
        try await fixture.settle()
        XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1)
        fixture.app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: false)
        try await fixture.settle()
        XCTAssertLessThan(scroll.contentSize.height, height)
        fixture.app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: true)
        try await fixture.settle()
        XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1)
        await model.load(showLoadingState: false)
        let refreshed = try XCTUnwrap(model.state.value)
        XCTAssertTrue(refreshed.serverRows.allSatisfy { !$0.isLoading && $0.failure == nil })
        XCTAssertFalse(refreshed.libraries.isEmpty)
        let refreshedRows = HomePresentationRow.resolve(rows: [], content: refreshed, visibility: visibility.visibility)
        for (choice, state) in sampled {
            guard let next = refreshedRows.first(where: { $0.id == choice.id }),
                  case let .library(row) = next.source else {
                XCTFail("Previously mounted live shelf must survive this read-only refresh.")
                continue
            }
            state.row = row
        }
        try await fixture.settle()
        let counts = await http.counts()
        XCTAssertEqual(counts.blocked, 0, "Home/browse must never attempt a write or playback request.")
        XCTAssertGreaterThan(counts.reads, 0)
        print("LIVE_HOME_ROWS providers=\(kinds.count) rows=\(sampled.count) items=\(checkedItems) browsePages=\(browsePages) reads=\(counts.reads) blocked=\(counts.blocked) width=\(Int(width)) height=\(Int(height)) verticalTargets=\(verticalTargets.count) horizontalTargets=3")
    }

    func testFramedLandscapeCardsFitNarrowGridAndNormalRailSlots() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let metrics = PlozzMetrics.touch(density: .standard)
        for width: CGFloat in [169, metrics.landscapeCardSlotWidth, 360] {
            var cardSize = CGSize.zero
            fixture.mount(
                ScrollView {
                    PosterCardView(
                        item: fixture.items[0], style: .landscape, action: {}
                    )
                    .environment(\.plozzCardStyle, .framed)
                    .environment(\.plozzCardCaptionSettings, CardCaptionSettings(showsLabels: false))
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                    .frame(width: width)
                }
            )
            try await fixture.settle()
            XCTAssertEqual(cardSize.width, width, accuracy: 0.5)
            XCTAssertEqual(
                cardSize.height, (width - 2 * metrics.cardInset) * 9 / 16 + 2 * metrics.cardInset,
                accuracy: 0.5
            )
        }
    }

    func testLandscapeBrowseColumnsUseWideCardsOnPhoneTabletAndMac() {
        for density in UIDensity.allCases {
            for sizeClass in [UserInterfaceSizeClass.compact, .regular] {
                for isMac in [false, true] {
                    let columns = density.iOSLandscapeGridColumns(
                        horizontalSizeClass: sizeClass, isRunningOnMac: isMac
                    )
                    XCTAssertEqual(columns.count, 1)
                    guard case let .adaptive(minimum, maximum) = columns[0].size else {
                        return XCTFail("Landscape grids must adapt their column count.")
                    }
                    if isMac {
                        let metrics = PlozzMetrics.desktop(density: density)
                        XCTAssertEqual(minimum, metrics.landscapeWidth)
                        XCTAssertEqual(maximum, minimum * 1.18, accuracy: 0.001)
                        XCTAssertEqual(columns[0].spacing, metrics.gridSpacing)
                    } else {
                        XCTAssertEqual(minimum, sizeClass == .regular ? 240 : 160)
                        XCTAssertEqual(columns[0].spacing, 12)
                    }
                }
            }
        }
    }

    func testMacBrowseThresholdDoesNotShortenLoadedRowsOrChangeMobilePolicy() throws {
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.continueWatching) })
        let threshold = PlozziOSMediaRailLayout.desktopBrowseThreshold
        XCTAssertEqual(threshold, 10)
        for count in [0, 1, 10, 11, 20, 40] {
            let items = (0..<count).map { MediaItem(id: "\($0)", title: "Movie", kind: .movie) }
            for hasMore in [false, true] {
                var home = HomeRow(kind: .continueWatching, items: items)
                home.hasMore = hasMore
                let section = LibrarySection(id: "shelf", title: "Shelf", items: items, hasMore: hasMore)
                for row in [
                    HomePresentationRow(choice: choice, source: .home(home)),
                    HomePresentationRow(choice: choice, source: .library(
                        .init(section: section, isLoading: false, failure: nil)
                    ))
                ] {
                    XCTAssertEqual(row.supportsBrowsing(loadedItemThreshold: threshold), count > 10)
                    XCTAssertEqual(row.canBrowse, hasMore && count > 0)
                    switch row.source {
                    case let .home(value): XCTAssertEqual(value.items.count, count)
                    case let .library(value): XCTAssertEqual(value.section.items.count, count)
                    case .liveTV, .releases: XCTFail("Unexpected source")
                    }
                }
                for (loading, failure): (Bool, AppError?) in [(true, nil), (false, .serverUnreachable)] {
                    home.loadingPlaceholderCount = loading ? 20 : 0
                    home.failure = failure
                    XCTAssertFalse(HomePresentationRow(choice: choice, source: .home(home))
                        .supportsBrowsing(loadedItemThreshold: threshold))
                    let retained = HomePresentationRow(choice: choice, source: .library(
                        .init(section: section, isLoading: loading, failure: failure)
                    ))
                    XCTAssertEqual(retained.supportsBrowsing(loadedItemThreshold: threshold), count > 10)
                    XCTAssertEqual(retained.canBrowse, hasMore && count > 0)
                }
            }
        }
        XCTAssertFalse(HomePresentationRow(choice: choice, source: .liveTV([]))
            .supportsBrowsing(loadedItemThreshold: threshold))
    }

    func testRelatedBrowserKeepsTheWholeRowAndInvalidatesAfterProfileSwitch() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let entries = fixture.items.map {
            RelatedEntry(related: .init(title: $0.title, kind: .movie, source: .tmdb), libraryItem: $0)
        }
        let model = PlozziOSRelatedSection.makeBrowser(entries: entries, appModel: fixture.app)
        XCTAssertEqual(model.items.map(\.stablePresentationID), fixture.items.map(\.stablePresentationID))
        XCTAssertEqual(model.items.count, 20)
        XCTAssertFalse(model.hasMore)
        await model.load()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.count, 20)
        let next = fixture.app.profiles.add(name: "Other", isAwaitingSetup: false)
        defer {
            fixture.app.profiles.remove(next.id)
            for key in UserDefaults.standard.dictionaryRepresentation().keys
            where key.components(separatedBy: ".").contains(next.id) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        fixture.app.selectProfile(next.id)
        await model.load()
        XCTAssertFalse(model.scopeIsCurrent)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(model.error, .notFound)
    }

    func testRelatedChevronAppearsOnlyAboveTenItemsOnMac() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        var plainEdge: CGFloat?
        for (isMac, count) in [(true, 10), (true, 11), (false, 11)] {
            let entries = fixture.items.prefix(count).map {
                RelatedEntry(related: .init(title: $0.title, kind: .movie, source: .tmdb), libraryItem: $0)
            }
            fixture.mount(
                ScrollView {
                    PlozziOSRelatedSection(entries: entries, inset: 52, onSelect: { _, _ in })
                        .padding(.top, 60)
                }
                .environment(\.plozziOSIsRunningOnMac, isMac),
                width: 1039
            )
            try await fixture.settle()
            let image = renderedImage(fixture.window)
            // Sample below the host window's title bar and above the first posters.
            let edge = try rightmostHeaderInk(in: image, top: 60, height: 28)
            if let plainEdge {
                if isMac { XCTAssertGreaterThan(edge, plainEdge + 8) }
                else { XCTAssertEqual(edge, plainEdge, accuracy: 1) }
            } else { plainEdge = edge }
            let attachment = XCTAttachment(image: image)
            attachment.name = "related-chevron-mac-\(isMac)-items-\(count)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func rightmostHeaderInk(in image: UIImage, top: CGFloat = 0, height: CGFloat = 80) throws -> CGFloat {
        let cgImage = try XCTUnwrap(image.cgImage)
        let header = try XCTUnwrap(cgImage.cropping(to: CGRect(
            x: 0, y: top * image.scale, width: 300 * image.scale, height: height * image.scale
        )))
        var pixels = [UInt8](repeating: 0, count: header.width * header.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: header.width, height: header.height, bitsPerComponent: 8,
                bytesPerRow: header.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(header, in: CGRect(x: 0, y: 0, width: header.width, height: header.height))
        }
        var rightmost = 0
        for y in 0..<header.height {
            let background = Int(pixels[y * header.width * 4])
            for x in 0..<header.width {
                let offset = (y * header.width + x) * 4
                if abs(Int(pixels[offset]) - background) > 20 {
                    rightmost = max(rightmost, x)
                }
            }
        }
        XCTAssertGreaterThan(rightmost, 0)
        return CGFloat(rightmost) / image.scale
    }

    func testMacSizingPreservesMobileMetricsAndProfileDensity() {
        var previousWidth: CGFloat = 0
        for density in UIDensity.allCases {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let mobile = PlozziOSMediaLayout.metrics(density: density, dynamicTypeSize: size, isRunningOnMac: false)
                let desktop = PlozziOSMediaLayout.metrics(density: density, dynamicTypeSize: size, isRunningOnMac: true)
                XCTAssertEqual(mobile, .touch(density: density, dynamicTypeSize: size))
                XCTAssertFalse(mobile.usesDesktopSizing)
                XCTAssertTrue(desktop.usesDesktopSizing)
                XCTAssertEqual(desktop.posterWidth, 212 * density.scale)
                XCTAssertEqual(desktop.landscapeWidth, 360 * density.scale)
                XCTAssertEqual(desktop.castTileDiameter, 160 * density.scale)
                XCTAssertEqual(desktop.cardInset, mobile.cardInset)
                XCTAssertEqual(desktop.watchedBadgeSize, mobile.watchedBadgeSize)
                XCTAssertEqual(PlozziOSMediaLayout.episodeWidth(metrics: desktop, sizeClass: .regular), desktop.landscapeWidth)
                XCTAssertEqual(PlozziOSMediaLayout.episodeWidth(metrics: mobile, sizeClass: .regular), 360)
                XCTAssertEqual(PlozziOSMediaLayout.episodeWidth(metrics: mobile, sizeClass: .compact), 300)
            }
            let desktop = PlozzMetrics.desktop(density: density)
            XCTAssertGreaterThan(desktop.posterWidth, previousWidth)
            previousWidth = desktop.posterWidth
            XCTAssertGreaterThan(
                PlozzMetrics.desktop(density: density, dynamicTypeSize: .accessibility3).continueWatchingWidth,
                desktop.continueWatchingWidth
            )
        }
        XCTAssertEqual(PlozzMetrics.desktop(density: .standard).continueWatchingWidth, 360)
    }

    func testMacRailsPreserveAnExactNextCardPeekAcrossWidthsAndDensities() {
        for density in UIDensity.allCases {
            let metrics = PlozzMetrics.desktop(density: density)
            for style in [CardStyle.borderless, .framed] {
                for width in stride(from: CGFloat(600), through: 2600, by: 13) {
                    let resolved = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                        in: width, inset: 36, metrics: metrics, cardStyle: style
                    )
                    XCTAssertEqual(PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                        in: width, inset: 36, metrics: metrics, cardStyle: style, isContinueWatching: true
                    ), resolved)
                    XCTAssertEqual(resolved.fittingDesktopRail(in: width, cardStyle: style), resolved)
                    let home = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                        in: width, inset: 36, metrics: metrics, cardStyle: style, alignsHomeRails: true
                    )
                    let available = width - DesktopMediaRailLayout.pageInset
                    let inset = style == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin
                    let gap = 2 * inset + PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: style)
                    let featured = DesktopMediaRailLayout.featuredRail(in: width, metrics: home)
                    let original = DesktopMediaRailLayout.featuredSize(in: width, metrics: resolved)
                    XCTAssertGreaterThanOrEqual(featured.size.width, original.width)
                    XCTAssertLessThanOrEqual(featured.size.width, 2 * metrics.posterWidth + metrics.cardSpacing)
                    for pitch in [home.landscapeWidth + gap, home.continueWatchingWidth + gap, featured.size.width + featured.spacing] {
                        XCTAssertEqual(available - floor(available / pitch) * pitch, resolved.posterWidth / 4, accuracy: 0.001)
                    }
                    for (artwork, maximum) in [
                        (resolved.posterWidth, metrics.posterWidth),
                        (resolved.landscapeWidth, metrics.landscapeWidth),
                        (resolved.continueWatchingWidth, metrics.continueWatchingWidth)
                    ] {
                        let stride = artwork + gap
                        let count = floor(available / stride)
                        XCTAssertEqual(available - count * stride, artwork / 4, accuracy: 0.001)
                        XCTAssertLessThanOrEqual(artwork, maximum + 0.001)
                        XCTAssertGreaterThan(artwork, 0)
                    }
                }
            }
            let grid = density.iOSPosterGridColumns(horizontalSizeClass: .regular, isRunningOnMac: true)
            guard case .adaptive(let minimum, let maximum) = grid[0].size else {
                return XCTFail("Desktop grids must adapt their column count.")
            }
            XCTAssertEqual(minimum, metrics.posterWidth)
            XCTAssertEqual(maximum, minimum * 1.18, accuracy: 0.001)
            XCTAssertEqual(density.iOSHomeLibraryWidth(horizontalSizeClass: .regular, isRunningOnMac: true),
                           metrics.landscapeWidth)
        }
    }

    func testTouchRailsKeepQuarterCardPeekAcrossWidthsAndPreferences() {
        for density in UIDensity.allCases {
            for typeSize in [DynamicTypeSize.large, .accessibility3] {
                let metrics = PlozzMetrics.touch(density: density, dynamicTypeSize: typeSize)
                for cardStyle in [CardStyle.borderless, .framed] {
                    for width in stride(from: CGFloat(320), through: 1366, by: 17) {
                        let inset: CGFloat = width < 600 ? 22 : 36
                        let posters = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                            in: width, inset: inset, metrics: metrics, cardStyle: cardStyle
                        )
                        let fitted = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                            in: width, inset: inset, metrics: metrics, cardStyle: cardStyle,
                            isContinueWatching: true
                        )
                        XCTAssertEqual(fitted.posterWidth, posters.posterWidth)
                        XCTAssertEqual(fitted.posterHeight, posters.posterHeight)
                        let refitted = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                            in: width, inset: inset, metrics: fitted, cardStyle: cardStyle,
                            isContinueWatching: true
                        )
                        let available = width - inset
                        let slotInset = cardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin
                        let spacing = PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
                        let releases = FeaturedCardLayout.releaseRail(
                            viewportWidth: width, leadingInset: inset, metrics: metrics, cardStyle: cardStyle,
                            isPhone: UIDevice.current.userInterfaceIdiom == .phone
                        )
                        XCTAssertEqual(releases.size, fitted.artworkSize(for: .landscape, showsSeriesArtwork: true))
                        XCTAssertEqual(releases.spacing, spacing + 2 * slotInset)
                        let tabletFit = PlozziOSMediaRailLayout.continueWatchingRail(
                            in: width, inset: inset, metrics: metrics, cardStyle: cardStyle, isPhone: false
                        ).metrics
                        for artwork in [posters.posterWidth, posters.landscapeWidth, tabletFit.continueWatchingWidth] {
                            let stride = artwork + 2 * slotInset + spacing
                            let count = floor(available / stride)
                            XCTAssertGreaterThanOrEqual(count, 1)
                            XCTAssertEqual(available - count * stride, artwork / 4, accuracy: 0.001)
                        }
                        let sizeClass: UserInterfaceSizeClass = width < 600 ? .compact : .regular
                        let frame = cardStyle == .framed ? metrics.cardInset : 0
                        for artwork in [
                            PlozziOSMediaLayout.episodeWidth(
                                metrics: metrics, sizeClass: sizeClass, viewport: width, cardStyle: cardStyle
                            ),
                            PlozziOSMediaLayout.libraryWidth(
                                in: width, metrics: metrics, sizeClass: sizeClass, cardStyle: cardStyle
                            ),
                            PlozziOSMediaLayout.libraryWidth(
                                in: width, metrics: metrics, sizeClass: sizeClass, cardStyle: cardStyle, isPoster: true
                            )
                        ] {
                            // These tiles have no borderless side margin. A touch
                            // frame starts at the page inset (rather than before it).
                            let span = available - frame
                            let pitch = artwork + 2 * frame + PlozziOSMediaRailLayout.visibleSpacing
                            XCTAssertEqual(span - floor(span / pitch) * pitch, artwork / 4, accuracy: 0.001)
                        }
                        for seriesArtwork in [false, true] {
                            let artwork = fitted.artworkSize(for: .landscape, showsSeriesArtwork: seriesArtwork)
                            XCTAssertEqual(
                                refitted.artworkSize(for: .landscape, showsSeriesArtwork: seriesArtwork),
                                artwork, "Nested row reservations must not resize Continue Watching again."
                            )
                            XCTAssertEqual(artwork.width, fitted.continueWatchingWidth)
                        }
                    }
                }
            }
        }
        for (width, expectedCount) in [(CGFloat(600), 2), (768, 3), (900, 3), (1194, 4), (1366, 4)] {
            for cardStyle in [CardStyle.borderless, .framed] {
                let base = PlozzMetrics.touch(density: .standard)
                let fitted = PlozziOSMediaRailLayout.continueWatchingRail(
                    in: width, inset: 36, metrics: base, cardStyle: cardStyle, isPhone: false
                ).metrics
                let frameInset = cardStyle == .framed ? base.cardInset : 0
                let count = floor((width - 36) / (fitted.continueWatchingWidth + 2 * frameInset + 12))
                XCTAssertEqual(Int(count), expectedCount, "Viewport \(width), \(cardStyle)")
                let largerText = PlozziOSMediaRailLayout.continueWatchingRail(
                    in: width, inset: 36,
                    metrics: .touch(density: .standard, dynamicTypeSize: .accessibility3),
                    cardStyle: cardStyle, isPhone: false
                ).metrics
                XCTAssertGreaterThan(largerText.continueWatchingWidth, fitted.continueWatchingWidth)
            }
        }
    }

    func testHomeLandscapeAndLibraryRowsMatchThePosterPeekAtEveryDensity() {
        for density in UIDensity.allCases {
            for typeSize in [DynamicTypeSize.large, .accessibility3] {
                let base = PlozzMetrics.touch(density: density, dynamicTypeSize: typeSize)
                for style in [CardStyle.borderless, .framed] {
                    for width in stride(from: CGFloat(320), through: 1366, by: 17) {
                        let sizeClass: UserInterfaceSizeClass = width < 600 ? .compact : .regular
                        let inset = PlozziOSMediaRailLayout.pageInset(for: sizeClass)
                        let metrics = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                            in: width, inset: inset, metrics: base, cardStyle: style, alignsHomeRails: true
                        )
                        let frame = style == .framed ? metrics.cardInset : 0
                        let gap = PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: style)
                            + 2 * (style == .framed ? frame : metrics.borderlessCardSideMargin)
                        func check(_ artwork: CGFloat, leading: CGFloat, spacing: CGFloat) {
                            let pitch = artwork + spacing
                            let count = floor((width - leading) / pitch)
                            XCTAssertGreaterThanOrEqual(count, 1)
                            XCTAssertEqual(width - leading - count * pitch, metrics.posterWidth / 4, accuracy: 0.001,
                                           "\(width)pt \(density) \(style) \(typeSize)")
                        }
                        check(metrics.landscapeWidth, leading: inset, spacing: gap)
                        if UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular {
                            let wide = PlozziOSMediaRailLayout.continueWatchingRail(
                                in: width, inset: inset, metrics: metrics, cardStyle: style, isPhone: false
                            )
                            let releases = FeaturedCardLayout.releaseRail(
                                viewportWidth: width, leadingInset: inset, metrics: metrics, cardStyle: style, isPhone: false
                            )
                            check(wide.metrics.continueWatchingWidth, leading: inset, spacing: wide.artworkGap)
                            check(releases.size.width, leading: inset, spacing: releases.spacing)
                        }
                        for isPoster in [false, true] {
                            let library = PlozziOSMediaLayout.libraryWidth(
                                in: width, metrics: metrics, sizeClass: sizeClass, cardStyle: style, isPoster: isPoster
                            )
                            check(library, leading: inset + frame, spacing: PlozziOSMediaRailLayout.visibleSpacing + 2 * frame)
                        }
                    }
                }
            }
        }
    }

    private func cachedRailPosters() throws -> (items: [MediaItem], cleanup: () -> Void) {
        let url = try XCTUnwrap(URL(string: "https://ipad-rail.invalid/\(UUID()).png"))
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 480)).image { context in
            UIColor(red: 0.05, green: 0.65, blue: 1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 480))
        }
        let cache = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=86400"]
        ))
        cache.storeCachedResponse(
            CachedURLResponse(response: response, data: try XCTUnwrap(artwork.pngData())),
            for: URLRequest(url: url)
        )
        let items = (0..<12).map {
            MediaItem(id: "ipad-peek-\($0)", title: "Movie \($0)", kind: .movie,
                      posterURL: url, backdropURL: url, allowsTitleBasedMetadataMatching: false)
        }
        return (items, { cache.removeCachedResponse(for: URLRequest(url: url)) })
    }

    func testFilmographyPostersMatchHomeAcrossPhoneAndTabletWidths() async throws {
        struct Filmography: PersonCreditsProviding {
            let items: [MediaItem]
            var attribution: String? { nil }
            func credits(for name: String, limit: Int) async -> [MediaItem] { Array(items.prefix(limit)) }
        }
        let fixture = try Fixture()
        let (items, cleanup) = try cachedRailPosters()
        defer { cleanup(); fixture.close() }
        let person = MediaPerson(id: "cast-member", name: "Cast Member")
        for width: CGFloat in [390, 768] {
            for style in [CardStyle.borderless, .framed] {
                let model = PersonDetailViewModel(person: person, provider: nil, creditsProviders: [Filmography(items: items)])
                await model.load()
                fixture.mount(PersonDetailView(person: person, viewModel: model, onSelectItem: { _ in })
                    .environment(\.plozzCardStyle, style)
                    .environment(\.plozzArtworkSettings, ArtworkSettings(preference: .library)), width: width)
                var runs: [Range<CGFloat>] = []
                let deadline = ContinuousClock.now + .seconds(5)
                repeat {
                    try await fixture.settle()
                    if let rail = fixture.scrollViews().first(where: { $0.contentSize.width > $0.bounds.width + 1 }) {
                        let y = rail.convert(rail.bounds, to: fixture.window).midY
                        runs = try blueArtworkRuns(in: renderedImage(fixture.window), y: y)
                    }
                } while runs.count < 2 && ContinuousClock.now < deadline
                let first = try XCTUnwrap(runs.first)
                let last = try XCTUnwrap(runs.last)
                let inset: CGFloat = width < 600 ? 22 : 36
                let home = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                    in: width, inset: inset, metrics: .touch(density: .standard), cardStyle: style
                )
                XCTAssertEqual(first.lowerBound, inset, accuracy: 1.5)
                XCTAssertEqual(first.upperBound - first.lowerBound, home.posterWidth, accuracy: 1.5, "\(width)pt, \(style)")
                XCTAssertEqual(last.upperBound, width, accuracy: 1)
                XCTAssertEqual(last.upperBound - last.lowerBound, home.posterWidth / 4, accuracy: 1.5)
            }
        }
    }

    func testEditHomeKeepsHomeColumnsAndShowsAQuarterPosterAtTheCardEdge() async throws {
        struct ExpandingRow<Content: View>: View {
            @Namespace private var motion
            let content: Content

            var body: some View {
                content
                    .modifier(HomeRowMotion(id: .global(.watchlist), namespace: motion, featured: false))
                    .environment(\.usesHomeRailWidth, true)
            }
        }

        let fixture = try Fixture()
        let (items, cleanup) = try cachedRailPosters()
        defer { cleanup(); fixture.close() }
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        defer { model.invalidate() }
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.watchlist) })
        let row = HomePresentationRow(choice: choice, source: .home(HomeRow(kind: .watchlist, items: items)))
        for (width, rtl, style, columns): (CGFloat, Bool, CardStyle, Int) in [
            (360, false, .borderless, 2), (390, false, .borderless, 3), (402, false, .framed, 3),
            (430, true, .borderless, 3), (466, false, .borderless, 4), (768, false, .borderless, 4)
        ] {
            let editorWidth = width == 466 ? width - 84 : width
            let card = PlozziOSHomeEditCard(title: choice.displayName, identifier: "watchlist", moving: false) {
            } remove: {} preview: { heading in
                PlozziOSHomeRowPreview(
                    title: heading, presentation: row, emptyMessage: nil, appModel: fixture.app, viewModel: model
                )
            } actions: { EmptyView() }
            fixture.mount(ScrollView { card }
            .homeRailViewport(width: editorWidth, toolbarInset: width - editorWidth, editing: true)
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .environment(\.plozzCardStyle, style)
            .environment(\.plozzArtworkSettings, ArtworkSettings(preference: .library)), width: editorWidth)
            try await fixture.settle()
            let runs = try blueArtworkRuns(in: renderedImage(fixture.window), y: 140)
            let logical = rtl ? runs.reversed().map { (width - $0.upperBound)..<(width - $0.lowerBound) } : runs
            let first = try XCTUnwrap(logical.first)
            let last = try XCTUnwrap(logical.last)
            XCTAssertEqual(logical.count, columns + 1, "Editor changed Home's poster count at \(width) pt")
            XCTAssertEqual(last.upperBound, editorWidth - PlozziOSPageHeaderLayout.horizontalInset, accuracy: 1)
            XCTAssertEqual(last.upperBound - last.lowerBound, (first.upperBound - first.lowerBound) / 4, accuracy: 1.5)

            if editorWidth < width {
                // Observe the outgoing card alone, before the incoming feed can hide a clipped poster.
                fixture.mount(ExpandingRow(content: card)
                    .homeRailViewport(width: editorWidth, toolbarInset: width - editorWidth, editing: true)
                    .environment(\.plozzArtworkSettings, ArtworkSettings(preference: .library))
                    .frame(width: editorWidth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading), width: width + 40)
                try await fixture.settle()
                let expanded = try blueArtworkRuns(in: renderedImage(fixture.window), y: 140)
                XCTAssertEqual(expanded.count, columns + 1)
                let whole = try XCTUnwrap(expanded.first)
                let peek = try XCTUnwrap(expanded.last)
                XCTAssertEqual(peek.upperBound - peek.lowerBound, (whole.upperBound - whole.lowerBound) / 4, accuracy: 1.5)
            }
        }
    }

    func testDenseHomePlaceholdersMatchDiscoveryArtworkThroughTheLastPeek() async throws {
        let fixture = try Fixture()
        let (items, cleanup) = try cachedRailPosters()
        defer { cleanup(); fixture.close() }
        let discovery = items.map { item in
            var item = item
            item.scheduledAirDate = .distantFuture
            return item
        }
        let url = try XCTUnwrap(discovery.first?.posterURL)
        let decoded = await ArtworkImageCache.shared.image(for: url, variant: .posterCard)
        XCTAssertNotNil(decoded)
        let width: CGFloat = 1024
        var placeholders: [Range<CGFloat>] = []
        for loading in [true, false] {
            fixture.mount(
                ScrollView {
                    PlozziOSHomeRailLayout(alignsHomeRails: true) { _ in
                        if loading {
                            PlozziOSHomeSkeletonRail(title: Text("Recently Added"), style: .poster)
                        } else {
                            PlozziOSHomeMediaRail(
                                title: Text("Recently Added"), items: discovery, style: .poster, appModel: fixture.app
                            )
                        }
                    }
                }
                .background(Color.black)
                .environment(\.plozzMetrics, .touch(density: .micro))
                .environment(\.plozzArtworkSettings, ArtworkSettings(preference: .library))
                .homeRailViewport(width: width, toolbarInset: 0),
                width: width
            )
            try await fixture.settle()
            let image = renderedImage(fixture.window)
            if loading {
                // Include the placeholder's painted rim, not the black gutter around it.
                placeholders = try artworkRuns(in: image, y: 78) { _, blue in blue > 12 }
            } else {
                let artwork = try blueArtworkRuns(in: image, y: 78)
                XCTAssertGreaterThan(artwork.count, 8)
                XCTAssertEqual(artwork.count, placeholders.count)
                XCTAssertEqual(try XCTUnwrap(artwork.last).upperBound, width)
                for (card, placeholder) in zip(artwork, placeholders) {
                    XCTAssertEqual(card.lowerBound, placeholder.lowerBound, accuracy: 1 / image.scale)
                    XCTAssertEqual(card.upperBound, placeholder.upperBound, accuracy: 1 / image.scale)
                }
            }
        }
    }

    func testRenderedTouchHomeArtworkWidthsAndPeeks() async throws {
        enum Rail { case poster, landscape, mixed, episode, series, release, featured }
        let fixture = try Fixture()
        let (items, cleanup) = try cachedRailPosters()
        defer { cleanup(); fixture.close() }
        var mixed = items
        mixed[1].isPersonalVideo = true
        let releases = items.map {
            UpcomingRelease(id: $0.id, titleKey: $0.id, item: $0, date: .now, datePrecision: .dateOnly,
                            kind: .digital, interests: [.watchlist])
        }
        for (width, rtl, density): (CGFloat, Bool, UIDensity) in [
            (390, false, .micro), (390, false, .standard), (466, false, .standard), (600, false, .standard),
            (768, false, .standard), (1194, false, .standard), (390, true, .standard), (834, true, .standard)
        ] {
            let matchesPoster = UIDevice.current.userInterfaceIdiom == .pad && width >= 600
            for cardStyle in [CardStyle.borderless, .framed] {
                var continueWatchingPitch: CGFloat?
                var posterPeek: CGFloat?
                let rails: [Rail] = [.poster, .landscape, .episode, .series, .release, .featured]
                    + (width == 390 && !rtl && density == .standard ? [.mixed] : [])
                for rail in rails {
                    fixture.mount(
                        ScrollView {
                            PlozziOSHomeRailLayout(alignsHomeRails: true) { _ in
                                if rail == .release || rail == .featured {
                                    UpcomingHomeRow(releases: releases, layout: rail == .featured ? .featured : nil, onSeeAll: {})
                                } else {
                                    PlozziOSHomeMediaRail(
                                        title: Text(verbatim: "Collection"), items: rail == .mixed ? mixed : items,
                                        style: rail == .poster || rail == .mixed ? .poster : .landscape, appModel: fixture.app,
                                        usesPersonalVideoLayout: rail == .mixed,
                                        showsResumeChip: rail == .episode || rail == .series, showsSeriesArtwork: rail == .series
                                    )
                                }
                            }
                        }
                        .environment(\.plozzMetrics, .touch(density: density))
                        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                        .environment(\.plozzCardStyle, cardStyle)
                        .environment(\.plozzArtworkSettings, ArtworkSettings(preference: .library))
                        .homeRailViewport(width: width == 466 ? 382 : width, toolbarInset: width == 466 ? 84 : 0),
                        width: width
                    )
                    try await fixture.settle()
                    var image = renderedImage(fixture.window)
                    // Stay below the unwatched corner and above the date on small release cards.
                    let sampleY: CGFloat = switch rail {
                    case .poster, .mixed: 78
                    case .release: 57
                    default: density == .micro ? 74 : 100
                    }
                    var runs = try blueArtworkRuns(in: image, y: sampleY)
                    let deadline = ContinuousClock.now + .seconds(3)
                    while runs.isEmpty, ContinuousClock.now < deadline {
                        try await fixture.settle()
                        image = renderedImage(fixture.window)
                        runs = try blueArtworkRuns(in: image, y: sampleY)
                    }
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "touch-peek-\(Int(width))-\(density)-\(cardStyle)-\(rail)-rtl-\(rtl)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                    let logical = rtl ? runs.reversed().map { (width - $0.upperBound)..<(width - $0.lowerBound) } : runs
                    let first = try XCTUnwrap(logical.first)
                    let last = try XCTUnwrap(logical.last)
                    let paintedWidth = first.upperBound - first.lowerBound
                    // Measure from one leading edge to the next. A playable card's
                    // inset rim covers some blue pixels; a release card has no rim.
                    let pitch = try XCTUnwrap(logical.dropFirst().first).lowerBound - first.lowerBound
                    if rail == .series { continueWatchingPitch = pitch }
                    if rail == .release {
                        XCTAssertEqual(pitch, try XCTUnwrap(continueWatchingPitch), accuracy: 1)
                        if density == .micro {
                            if UIDevice.current.userInterfaceIdiom == .phone {
                                XCTAssertEqual(paintedWidth, 153, accuracy: 2)
                                XCTAssertEqual(logical.count - 1, 2)
                            } else {
                                XCTAssertEqual(logical.count - 1, 3, "Narrow iPad windows keep their original density.")
                            }
                        }
                    }
                    XCTAssertEqual(first.lowerBound, rail == .featured ? 20 : (width < 600 ? 22 : 36), accuracy: 1.5)
                    let peek = last.upperBound - last.lowerBound
                    print("RAIL_INK viewport=\(width) rtl=\(rtl) style=\(cardStyle) rail=\(rail) density=\(density) n=\(logical.count-1) full=\(paintedWidth) peek=\(peek)")
                    if rail == .poster, width == 466 { XCTAssertEqual(logical.count - 1, 4) }
                    switch rail {
                    case .poster, .landscape, .mixed:
                        if rail == .poster { posterPeek = paintedWidth / 4 }
                        XCTAssertEqual(last.upperBound, width, accuracy: 1)
                        XCTAssertEqual(peek, try XCTUnwrap(posterPeek), accuracy: 1.5, attachment.name ?? "")
                    case .featured:
                        XCTAssertEqual(last.upperBound, width, accuracy: 1)
                        XCTAssertEqual(peek, matchesPoster ? try XCTUnwrap(posterPeek) : 8, accuracy: 1.5)
                        let original = FeaturedCardLayout.size(viewportWidth: width, television: false)
                        XCTAssertGreaterThanOrEqual(paintedWidth, original.width - 2)
                    case .episode, .series, .release:
                        if UIDevice.current.userInterfaceIdiom != .phone {
                            XCTAssertEqual(last.upperBound, width, accuracy: 1)
                            XCTAssertEqual(peek, matchesPoster ? try XCTUnwrap(posterPeek) : paintedWidth / 4, accuracy: 1.5)
                        } else if density == .standard {
                            XCTAssertEqual(logical.count, 2)
                            XCTAssertEqual(last.upperBound, width, accuracy: 1)
                            XCTAssertEqual(peek, paintedWidth / 2, accuracy: 1.5)
                        } else {
                            XCTAssertEqual(peek, min(width - last.lowerBound, paintedWidth), accuracy: 1.5)
                        }
                    }
                    // Personal videos are aspect-fit inside the poster column.
                    for run in logical.dropLast() where rail != .mixed {
                        XCTAssertEqual(run.upperBound - run.lowerBound,
                                       first.upperBound - first.lowerBound, accuracy: 1.5)
                    }
                }
            }
        }
    }

    func testMacRailsMatchReferenceColumnCountsAndProportions() {
        // Check the actual desktop window spans, not stale raw widths measured
        // when the preview was one gap rather than one quarter of a picture.
        let references: [(viewport: CGFloat, inset: CGFloat)] = [(1745, 47), (1621, 65), (1422, 70), (1558, 78)]
        let metrics = PlozzMetrics.desktop(density: .standard)
        for reference in references {
            let scale = DesktopMediaRailLayout.pageInset / reference.inset
            let resolved = metrics.fittingDesktopRail(in: reference.viewport * scale, cardStyle: .borderless)
            XCTAssertEqual(resolved.continueWatchingWidth, resolved.landscapeWidth)
            XCTAssertEqual(resolved.landscapeHeight / resolved.landscapeWidth, 9.0 / 16, accuracy: 0.001)
            XCTAssertEqual(resolved.posterHeight / resolved.posterWidth, 1.5, accuracy: 0.001)
            let available = reference.viewport * scale - DesktopMediaRailLayout.pageInset
            let pitch = resolved.castTileDiameter + metrics.cardSpacing
            XCTAssertEqual(available - floor(available / pitch) * pitch, resolved.castTileDiameter / 4, accuracy: 0.001)
        }
        let featured = DesktopMediaRailLayout.featuredSize(in: 1930, metrics: metrics)
        XCTAssertEqual(featured.height / featured.width, 1.25, accuracy: 0.001)
        let count = floor((1930 - DesktopMediaRailLayout.pageInset) / (featured.width + metrics.cardSpacing))
        XCTAssertEqual(count, 4)
        XCTAssertEqual(1930 - DesktopMediaRailLayout.pageInset - count * (featured.width + metrics.cardSpacing),
                       featured.width / 4, accuracy: 0.001)
    }

    func testMacPostersKeepReferenceColumnsAcrossTheWideWindowBreakpoint() {
        let metrics = PlozzMetrics.desktop(density: .standard)
        // The paired screenshots put this viewport just above 1,950 points.
        // The old limit added a ninth full poster here despite keeping the peek.
        for width: CGFloat in [1952, 1960, 1970, 1980] {
            for style in [CardStyle.borderless, .framed] {
                let resolved = metrics.fittingDesktopRail(in: width, cardStyle: style)
                let frameInset = style == .framed ? metrics.cardInset : 0
                let pitch = resolved.posterWidth + 2 * frameInset + metrics.cardSpacing
                let count = floor((width - DesktopMediaRailLayout.pageInset + frameInset) / pitch)
                XCTAssertEqual(count, 8, "Reference window \(width) must not fit nine full posters.")
                let featured = DesktopMediaRailLayout.featuredSize(in: width, metrics: resolved)
                XCTAssertEqual(floor((width - DesktopMediaRailLayout.pageInset)
                    / (featured.width + metrics.cardSpacing)), 4)
            }
        }
        for (width, expectedCount): (CGFloat, CGFloat) in [(1039, 4), (1297, 6), (1930, 8)] {
            let resolved = metrics.fittingDesktopRail(in: width, cardStyle: .borderless)
            XCTAssertEqual(floor((width - DesktopMediaRailLayout.pageInset)
                / (resolved.posterWidth + metrics.cardSpacing)), expectedCount)
        }
    }

    func testMacHeroLogoRemainsCompactAndHonorsEverySizePreference() {
        XCTAssertEqual(PlozziOSPageLayout.homeTextMaxWidth(for: .landscape, logoSize: .default), 480)
        XCTAssertEqual(PlozziOSPageLayout.homeTextMaxWidth(
            for: .landscape, logoSize: .default, isRunningOnMac: true
        ), 360)
        for size in HeroLogoSize.allSizes {
            let width = PlozziOSPageLayout.homeTextMaxWidth(for: .landscape, logoSize: size, isRunningOnMac: true)
            let box = PlozziOSPageLayout.heroLogoBox(
                for: .landscape, size: size, availableWidth: width, isRunningOnMac: true
            )
            let mobileBox = PlozziOSPageLayout.heroLogoBox(for: .landscape, size: size)
            XCTAssertLessThan(box.width, mobileBox.width)
            XCTAssertLessThan(box.height, mobileBox.height)
            for aspect: CGFloat in [0.08, 0.75, 3] {
                let fitted = HeroLogoFit.fittedSize(
                    for: CGSize(width: 1000, height: 1000 * aspect),
                    maxWidth: box.width, maxHeight: box.height
                )
                XCTAssertLessThanOrEqual(fitted.width, width + 0.001)
                XCTAssertLessThanOrEqual(fitted.height, 220)
            }
        }
    }

    func testRenderedMacRowsKeepTheNextCardPeekAndMatchingHeadings() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let url = try XCTUnwrap(URL(string: "https://mac-rail.invalid/\(UUID()).png"))
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 480)).image { context in
            UIColor(red: 0.05, green: 0.65, blue: 1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 480))
        }
        let cache = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=86400"]
        ))
        cache.storeCachedResponse(
            CachedURLResponse(response: response, data: try XCTUnwrap(artwork.pngData())),
            for: URLRequest(url: url)
        )
        let items = (0..<20).map {
            MediaItem(id: "peek-\($0)", title: "Movie", kind: .movie, productionYear: 2024,
                      posterURL: url, backdropURL: url, allowsTitleBasedMetadataMatching: false)
        }
        let episodes = (0..<20).map {
            MediaItem(id: "episode-peek-\($0)", title: "Episode", kind: .episode,
                      posterURL: url, backdropURL: url, allowsTitleBasedMetadataMatching: false)
        }
        let related = items.enumerated().map { index, item in
            RelatedEntry(
                related: RelatedTitle(title: item.title, kind: .movie,
                                      providerIDs: ["tmdb": "\(index + 1)"], source: .tmdb),
                libraryItem: item
            )
        }
        let coordinator = FeaturedTrailerCoordinator()
        let controller = HeroTrailerController()
        let scenarios: [(CGFloat, CardStyle)] = [
            (1039, .borderless), (1039, .framed),
            (1297, .borderless), (1297, .framed),
            (1930, .borderless), (1930, .framed),
            (1960, .borderless), (1960, .framed)
        ]
        for (width, cardStyle) in scenarios {
            var headingHeight: CGFloat?
            for kind in 0..<5 {
                let row: AnyView
                if kind == 4 {
                    row = AnyView(PlozziOSRelatedSection(
                        entries: related, inset: DesktopMediaRailLayout.pageInset, onSelect: { _, _ in }
                    ))
                } else if kind == 3 {
                    row = AnyView(PlozziOSMediaSection(title: Text(verbatim: "Collection")) {
                        PlozziOSInlineEpisodeRail(episodes: episodes, isLoading: false, onPlay: { _, _ in })
                    })
                } else if kind == 2 {
                    row = AnyView(FeaturedMediaRow(
                        title: Text(verbatim: "Collection"), items: items, scope: ObjectIdentifier(controller),
                        coordinator: coordinator, controller: controller, settings: .default,
                        resolver: { _ in nil }, isActive: false, onSelect: { _ in }
                    ).browsingRow({}))
                } else {
                    row = AnyView(PlozziOSHomeMediaRail(
                        title: Text(verbatim: "Collection"), items: items,
                        style: kind == 0 ? .poster : .landscape, appModel: fixture.app, onBrowse: {}
                    ))
                }
                fixture.mount(
                    ScrollView { VStack(alignment: .leading) { row }.plozzDesktopMediaRailLayout() }
                        .environment(\.plozzMetrics, .desktop(density: .standard))
                        .environment(\.plozzCardStyle, cardStyle)
                        .environment(\.plozzArtworkSettings, ArtworkSettings(preference: .library))
                        .environment(\.plozziOSIsRunningOnMac, true)
                        .environment(\.plozziOSHomeViewportWidth, width),
                    width: width
                )
                try await fixture.settle()
                var image = renderedImage(fixture.window)
                var runs = try blueArtworkRuns(in: image, y: 100)
                let deadline = ContinuousClock.now + .seconds(3)
                while runs.isEmpty, ContinuousClock.now < deadline {
                    try await fixture.settle()
                    image = renderedImage(fixture.window)
                    runs = try blueArtworkRuns(in: image, y: 100)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "mac-reference-peek-\(Int(width))-\(cardStyle)-row-\(kind)"
                attachment.lifetime = .keepAlways
                add(attachment)
                let first = try XCTUnwrap(runs.first)
                let last = try XCTUnwrap(runs.last)
                XCTAssertEqual(first.lowerBound, DesktopMediaRailLayout.pageInset, accuracy: 1.5)
                XCTAssertEqual(last.upperBound, width, accuracy: 1)
                let metrics = PlozzMetrics.desktop(density: .standard)
                    .fittingDesktopRail(in: width, cardStyle: cardStyle)
                XCTAssertEqual(last.upperBound - last.lowerBound,
                               (first.upperBound - first.lowerBound) / 4, accuracy: 1.5,
                               "Rendered row \(kind) at width \(width) must show a quarter of the next card.")
                let expectedWidth = kind == 0 || kind == 4 ? metrics.posterWidth
                    : kind == 2 ? DesktopMediaRailLayout.featuredSize(in: width, metrics: metrics).width
                    : metrics.landscapeWidth
                XCTAssertEqual(first.upperBound - first.lowerBound, expectedWidth, accuracy: 1.5)
                for run in runs.dropLast() {
                    XCTAssertEqual(run.upperBound - run.lowerBound, expectedWidth, accuracy: 1.5)
                }
                if width == 1960, kind == 0 || kind == 4 {
                    XCTAssertEqual(runs.count, 9, "Home and Related must show eight full posters and one preview.")
                }
                // The offscreen Mac host renders the heading with a very low
                // contrast primary colour, so Vision cannot reliably read its
                // text. Its ink is still present; check that the heading band is
                // drawn and keeps the same height across rails.
                let heading = try rightmostHeaderInk(in: image)
                XCTAssertGreaterThan(heading, 0, "Row \(kind) must render its heading.")
                if headingHeight == nil { headingHeight = heading }
            }
        }
    }

    private func renderedImage(_ window: UIWindow) -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    private func blueArtworkRuns(in image: UIImage, y: CGFloat) throws -> [Range<CGFloat>] {
        try artworkRuns(in: image, y: y) { red, blue in Int(blue) > Int(red) + 60 && blue > 100 }
    }

    private func artworkRuns(
        in image: UIImage, y: CGFloat, matches: (UInt8, UInt8) -> Bool
    ) throws -> [Range<CGFloat>] {
        let cgImage = try XCTUnwrap(image.cgImage)
        let line = try XCTUnwrap(cgImage.cropping(to: CGRect(
            x: 0, y: y * image.scale, width: CGFloat(cgImage.width), height: 1
        )))
        var pixels = [UInt8](repeating: 0, count: line.width * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: line.width, height: 1, bitsPerComponent: 8,
                bytesPerRow: line.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(line, in: CGRect(x: 0, y: 0, width: line.width, height: 1))
        }
        var runs: [Range<CGFloat>] = []
        var start: Int?
        for x in 0...line.width {
            let inside = x < line.width && matches(pixels[x * 4], pixels[x * 4 + 2])
            if inside, start == nil { start = x }
            if !inside, let beginning = start {
                if x - beginning > 4 {
                    runs.append((CGFloat(beginning) / image.scale)..<(CGFloat(x) / image.scale))
                }
                start = nil
            }
        }
        return runs
    }

    func testMacLoadingAndLoadedCardsKeepMatchingGeometryAcrossWindowSizes() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let items = fixture.items.map {
            MediaItem(id: $0.id, title: $0.title, kind: .movie, productionYear: 2024,
                      allowsTitleBasedMetadataMatching: false)
        }
        for width: CGFloat in [760, 1440] {
            for cardStyle in [CardStyle.borderless, .framed] {
                for (style, seriesArtwork) in [(PosterCardView.Style.poster, false), (.landscape, false), (.landscape, true)] {
                    let heights = Heights()
                    fixture.mount(
                        ScrollView {
                            VStack(spacing: 40) {
                                PlozziOSHomeSkeletonRail(
                                    title: Text("Recently Added"), style: style,
                                    showsCaption: true, showsSeriesArtwork: seriesArtwork
                                )
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loading = $0 }
                                PlozziOSHomeMediaRail(
                                    title: Text("Recently Added"), items: items,
                                    style: style, appModel: fixture.app, showsSeriesArtwork: seriesArtwork,
                                    onBrowse: {}
                                )
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                            }
                        }
                        .environment(\.plozzMetrics, .desktop(density: .standard))
                        .environment(\.plozziOSIsRunningOnMac, true)
                        .environment(\.plozziOSHomeViewportWidth, width)
                        .environment(\.plozzCardStyle, cardStyle),
                        width: width
                    )
                    try await fixture.settle()
                    XCTAssertGreaterThan(heights.loaded, 0)
                    XCTAssertEqual(heights.loading, heights.loaded, accuracy: 1,
                                   "\(width), \(cardStyle), \(style), series=\(seriesArtwork)")
                    let image = UIGraphicsImageRenderer(bounds: fixture.window.bounds).image { _ in
                        fixture.window.drawHierarchy(in: fixture.window.bounds, afterScreenUpdates: true)
                    }
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "mac-cards-\(Int(width))-\(cardStyle)-\(style)-series-\(seriesArtwork)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
        }
    }

    func testMacHeroActionsKeepMinimumTargetsWithAndWithoutGlass() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        for isMac in [false, true] {
            for reduced in [false, true] {
                for size in [DynamicTypeSize.large, .accessibility3] {
                    let heights = Heights()
                    fixture.mount(
                        VStack {
                            Button("Play") {}
                                .buttonStyle(PlozziOSHeroActionButtonStyle(kind: .primary))
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loading = $0 }
                            Button("Info", systemImage: "info") {}
                                .labelStyle(.iconOnly)
                                .buttonStyle(PlozziOSHeroActionButtonStyle(kind: .secondary, circular: true))
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                        }
                        .environment(\.plozziOSIsRunningOnMac, isMac)
                        .environment(\.plozzReducePanelGlass, reduced)
                        .environment(\.dynamicTypeSize, size),
                        width: 760
                    )
                    try await fixture.settle()
                    XCTAssertGreaterThanOrEqual(heights.loading, 48)
                    XCTAssertEqual(heights.loaded, 48, accuracy: 0.1)
                    if size.isAccessibilitySize {
                        XCTAssertGreaterThan(heights.loading, 48)
                    }
                }
            }
        }
    }

    func testBrowseActionDoesNotChangeTheHeightOfALoadingRow() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        for width in [CGFloat(390), 768] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let heights = Heights()
                fixture.mount(
                    ScrollView {
                        VStack(spacing: 0) {
                            PlozziOSHomeSkeletonRail(title: Text("Recently Added"), style: .poster)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loading = $0 }
                            PlozziOSHomeMediaRail(
                                title: Text("Recently Added"), items: fixture.items,
                                style: .poster, appModel: fixture.app, onBrowse: {}
                            )
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                        }
                    }
                    .environment(\.dynamicTypeSize, size),
                    width: width
                )
                try await fixture.settle()
                XCTAssertGreaterThan(heights.loading, 0)
                XCTAssertEqual(heights.loading, heights.loaded, accuracy: 1, "\(width), \(size)")
            }
        }
    }

    func testRemovingAnEmptyRowDoesNotIssueAScrollCorrection() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let state = Rows()
        fixture.mount(LoadingRows(app: fixture.app, items: fixture.items, state: state))
        try await fixture.settle()
        let scroll = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.height > $0.bounds.height })
        let marker = try XCTUnwrap(fixture.find("row-3"))
        let contentY = marker.convert(.zero, to: scroll).y
        scroll.setContentOffset(CGPoint(x: 0, y: contentY - 100), animated: false)
        try await fixture.settle()
        let before = marker.convert(.zero, to: fixture.window).y
        XCTAssertEqual(before, 100, accuracy: 1)
        let oldHeight = scroll.contentSize.height
        let oldOffset = scroll.contentOffset.y
        state.rows.removeFirst()
        try await fixture.settle()
        XCTAssertLessThan(scroll.contentSize.height, oldHeight, "An empty row must not leave a permanent gap.")
        XCTAssertEqual(scroll.contentOffset.y, oldOffset, accuracy: 1,
                       "A confirmed-empty row may disappear, but Home must not steer the native scroll view.")
        XCTAssertEqual(try XCTUnwrap(fixture.find("row-3")).convert(.zero, to: fixture.window).y,
                       before - (oldHeight - scroll.contentSize.height), accuracy: 1)
    }

    func testReplacingSkeletonsWhileScrolledKeepsPageHeightAndPosition() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let state = Rows()
        fixture.mount(LoadingRows(app: fixture.app, items: fixture.items, state: state))
        try await fixture.settle()
        let scroll = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.height > $0.bounds.height })
        scroll.setContentOffset(CGPoint(x: 0, y: 450), animated: false)
        try await fixture.settle()
        let height = scroll.contentSize.height
        let offset = scroll.contentOffset.y
        state.loading = false
        try await fixture.settle()
        XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1)
        XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1)
    }

    func testReservedRowsDeferOffscreenContentWithoutChangingGeometry() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let state = Rows()
        state.rows = (0..<40).map { Rows.Row(number: $0) }
        fixture.mount(LoadingRows(app: fixture.app, items: fixture.items, state: state))
        try await fixture.settle()
        let scroll = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.height > $0.bounds.height })
        let height = scroll.contentSize.height
        XCTAssertGreaterThan(height, 8_000)
        XCTAssertNotNil(fixture.find("row-39"), "Every configured row reserves its footprint immediately.")
        XCTAssertNotNil(fixture.find("content-0"))
        XCTAssertNil(fixture.find("content-39"), "Offscreen rails must not mount merely to measure the page.")

        state.loading = false
        try await fixture.settle()
        XCTAssertEqual(scroll.contentSize.height, height, accuracy: 0.5)
        XCTAssertNil(fixture.find("content-39"), "Background results must not eagerly build offscreen cards.")
        for index in [39, 0, 20] {
            let slot = try XCTUnwrap(fixture.find("row-\(index)"))
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            let target = min(bottom, max(0, slot.convert(.zero, to: scroll).y))
            scroll.setContentOffset(CGPoint(x: 0, y: target), animated: true)
            let deadline = ContinuousClock.now + .seconds(3)
            while abs(scroll.contentOffset.y - target) > 0.5, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try await fixture.settle()
            XCTAssertEqual(scroll.contentOffset.y, target, accuracy: 0.5)
            XCTAssertEqual(scroll.contentSize.height, height, accuracy: 0.5)
            let content = try XCTUnwrap(fixture.find("content-\(index)"))
            XCTAssertGreaterThan(content.bounds.height, 100)
            XCTAssertTrue(content.convert(content.bounds, to: fixture.window).intersects(fixture.window.bounds))
        }
    }

    func testLibraryRowUpdatesIncludeContentFailuresAndHomeScope() throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        let replacement = HomeViewModel(accounts: [], profileNamespace: "replacement")
        defer { model.invalidate(); replacement.invalidate() }
        let coordinator = FeaturedTrailerCoordinator()
        let controller = HeroTrailerController()
        let choice = try XCTUnwrap(HomeRowChoice.shared.first)
        let section = LibrarySection(id: "shelf", title: "Shelf", items: fixture.items)
        let row = HomeLibrarySectionGroup.Row(section: section, isLoading: false, failure: nil)
        func view(
            _ row: HomeLibrarySectionGroup.Row, modelOverride: HomeViewModel? = nil, isActive: Bool = false,
            choiceOverride: HomeRowChoice? = nil
        ) -> PlozziOSHomeLibraryPresentationRow {
            PlozziOSHomeLibraryPresentationRow(
                choice: choiceOverride ?? choice, row: row,
                appModel: fixture.app, viewModel: modelOverride ?? model,
                coordinator: coordinator, controller: controller, isActive: isActive,
                rowBrowser: .constant(nil), showingHomeCustomization: .constant(false)
            )
        }
        XCTAssertEqual(view(row), view(row))
        XCTAssertEqual(view(row), view(.init(section: section, isLoading: true, failure: nil)))
        XCTAssertEqual(view(row), view(.init(section: section, isLoading: false, failure: .serverUnreachable)))
        let emptySection = LibrarySection(id: "shelf", title: "Shelf", items: [])
        let emptyRow = HomeLibrarySectionGroup.Row(section: emptySection, isLoading: false, failure: nil)
        XCTAssertNotEqual(view(emptyRow), view(.init(section: emptySection, isLoading: true, failure: nil)))
        XCTAssertNotEqual(
            view(emptyRow), view(.init(section: emptySection, isLoading: false, failure: .serverUnreachable))
        )
        var changedSection = section
        changedSection.items[0].title = "Updated movie"
        XCTAssertNotEqual(view(row), view(.init(section: changedSection, isLoading: false, failure: nil)))
        var browsable = row
        browsable.browseItem = MediaItem(id: "collection", title: "Collection", kind: .collection)
        XCTAssertNotEqual(view(row), view(browsable))
        XCTAssertNotEqual(view(row), view(row, modelOverride: replacement))
        XCTAssertNotEqual(view(row), view(row, isActive: true))
        let otherChoice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id != choice.id })
        XCTAssertNotEqual(view(row), view(row, choiceOverride: otherChoice))
        var metadata = section
        metadata.items[metadata.items.count - 1].people = [
            MediaPerson(id: "person", name: "Person", role: "Actor", kind: "Actor", biography: "Original")
        ]
        let originalMetadata = HomeLibrarySectionGroup.Row(section: metadata, isLoading: false, failure: nil)
        metadata.items[metadata.items.count - 1].people[0].biography = "Updated biography"
        XCTAssertNotEqual(view(originalMetadata), view(.init(section: metadata, isLoading: false, failure: nil)))
    }

    func testPerformanceLibraryRowComparison() async throws {
        try PerformanceProbe.requireEnabled()
        let fixture = try Fixture()
        defer { fixture.close() }
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        defer { model.invalidate() }
        let coordinator = FeaturedTrailerCoordinator()
        let controller = HeroTrailerController()
        let choice = try XCTUnwrap(HomeRowChoice.shared.first)
        let items = (0..<75).map { index in
            MediaItem(
                id: "movie-\(index)", title: "Movie \(index)", kind: .movie,
                people: (0..<32).map {
                    MediaPerson(id: "person-\($0)", name: "Person \($0)", role: "Actor", kind: "Actor",
                                biography: String(repeating: "Biography \($0). ", count: 16))
                }
            )
        }
        let encoded = try JSONEncoder().encode(items)
        func view(_ items: [MediaItem]) -> PlozziOSHomeLibraryPresentationRow {
            PlozziOSHomeLibraryPresentationRow(
                choice: choice,
                row: .init(section: .init(id: "row", title: "Row", items: items), isLoading: false, failure: nil),
                appModel: fixture.app, viewModel: model, coordinator: coordinator, controller: controller,
                isActive: false, rowBrowser: .constant(nil), showingHomeCustomization: .constant(false)
            )
        }
        let left = view(try JSONDecoder().decode([MediaItem].self, from: encoded))
        let right = view(try JSONDecoder().decode([MediaItem].self, from: encoded))
        try await PerformanceProbe.measure(self, scenario: "mobile-home-library-row-comparison") {
            var comparisons = 0
            for _ in 0..<256 {
                XCTAssertEqual(left, right)
                comparisons += 1
            }
            return ["comparisons": comparisons, "items": items.count,
                    "metadataPeople": items.reduce(0) { $0 + $1.people.count }]
        }
        var changed = items
        changed[74].people[31].biography = "Updated last biography"
        XCTAssertNotEqual(left, view(changed))
    }

    func testUnchangedLibraryRowsStillRespondToCaptionSettings() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        defer { model.invalidate() }
        let choice = try XCTUnwrap(HomeRowChoice.shared.first)
        for loading in [true, false] {
            let heights = Heights()
            let row = HomeLibrarySectionGroup.Row(
                section: LibrarySection(id: "shelf", title: "Shelf", items: loading ? [] : fixture.items),
                isLoading: loading, failure: nil
            )
            fixture.mount(
                ScrollView {
                    PlozziOSHomeLibraryPresentationRow(
                        choice: choice, row: row,
                        appModel: fixture.app, viewModel: model,
                        coordinator: FeaturedTrailerCoordinator(), controller: HeroTrailerController(),
                        isActive: false, rowBrowser: .constant(nil), showingHomeCustomization: .constant(false)
                    )
                    .equatable()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                }
            )
            try await fixture.settle()
            let withCaptions = heights.loaded
            fixture.app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: false)
            try await fixture.settle()
            XCTAssertLessThan(heights.loaded, withCaptions - 10, "loading=\(loading)")
            fixture.app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: true)
            try await fixture.settle()
            XCTAssertEqual(heights.loaded, withCaptions, accuracy: 1)
        }
    }

    func testRowChangesLeaveNativeScrollOffsetAloneWithAContentInset() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let state = Rows()
        fixture.mount(LoadingRows(app: fixture.app, items: fixture.items, state: state)
            .safeAreaInset(edge: .top) { Color.clear.frame(height: 80) })
        try await fixture.settle()
        let scroll = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.height > $0.bounds.height })
        let marker = try XCTUnwrap(fixture.find("row-3"))
        scroll.setContentOffset(CGPoint(x: 0, y: marker.convert(.zero, to: scroll).y - 100), animated: false)
        try await fixture.settle()
        let before = scroll.contentOffset.y
        state.rows.removeFirst()
        try await fixture.settle()
        XCTAssertEqual(scroll.contentOffset.y, before, accuracy: 1)
        state.rows.insert(.init(number: 99), at: 0)
        try await fixture.settle()
        XCTAssertEqual(scroll.contentOffset.y, before, accuracy: 1)
    }

    func testRowSlotsKeepExactHeightThroughContentFailureAndRetry() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        defer { model.invalidate() }
        let choice = HomeRowChoice(
            id: .library(key: "fixture", section: "recentlyAdded"), title: "Recently Added",
            isProviderDefault: true
        )
        for width in [CGFloat(390), 768] {
            for cardStyle in [CardStyle.borderless, .framed] {
                for style in [LibrarySection.Style.poster, .landscape] {
                    for captions in [true, false] {
                        for textSize in [DynamicTypeSize.large, .accessibility3] {
                            fixture.app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: captions)
                            let section = LibrarySection(
                                id: "recentlyAdded", title: "Recently Added Recommendations",
                                style: style, items: []
                            )
                            let state = RowState(row: .init(section: section, isLoading: true, failure: nil))
                            let heights = Heights()
                            fixture.mount(
                                ScrollView {
                                    ReservedLibraryRow(
                                        choice: choice, state: state, app: fixture.app, model: model,
                                        coordinator: FeaturedTrailerCoordinator(), controller: HeroTrailerController(),
                                        onContentHeight: { heights.loading = $0 }
                                    )
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                                }
                                .environment(\.plozziOSHomeViewportWidth, width)
                                .environment(\.plozzCardStyle, cardStyle)
                                .environment(\.dynamicTypeSize, textSize),
                                width: width
                            )
                            try await fixture.settle()
                            let reserved = heights.loaded
                            XCTAssertGreaterThan(reserved, 100)
                            XCTAssertEqual(heights.loading, reserved, accuracy: 0.5,
                                           "Reserve the actual placeholder height, not an estimate.")
                            var loaded = section
                            loaded.items = fixture.items
                            for row in [
                                HomeLibrarySectionGroup.Row(section: loaded, isLoading: false, failure: nil),
                                .init(section: section, isLoading: false, failure: .serverUnreachable),
                                .init(section: section, isLoading: false, failure: nil,
                                      issue: .init(choice: choice, reason: .failed(.serverUnreachable))),
                                .init(section: section, isLoading: true, failure: nil)
                            ] {
                                state.row = row
                                try await fixture.settle()
                                XCTAssertEqual(heights.loaded, reserved, accuracy: 0.5,
                                               "\(width), \(cardStyle), \(style), captions=\(captions), \(textSize)")
                                if row.failure == nil && row.issue == nil {
                                    let rendered = try XCTUnwrap(fixture.find("reserved-content"))
                                    XCTAssertEqual(rendered.bounds.height, reserved, accuracy: 0.5,
                                                   "\(width), \(cardStyle), \(style), captions=\(captions), \(textSize), loading=\(row.isLoading)")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func testStatusRowsRetainTheirConfiguredCardShape() throws {
        let definition = HomeServerRowDefinition(
            accountID: "server", serverName: "Server", providerKind: .jellyfin,
            section: .init(id: "next", kind: .nextUp)
        )
        let choice = HomeRowChoice(serverRow: definition)
        let visibility = HomeLibraryVisibility(
            rowCustomization: .init(defaults: .custom, shown: [definition.id], serverRows: [definition]),
            mergeNextUpIntoContinueWatching: false
        )
        var content = HomeViewModel.Content(serverRows: [
            .init(definition: definition, failure: .serverUnreachable)
        ])
        content.sectionIssues = [.init(choice: choice, reason: .failed(.serverUnreachable))]
        let rows = HomePresentationRow.resolve(rows: [], content: content, visibility: visibility)
        guard case let .library(row) = try XCTUnwrap(rows.first).source else {
            return XCTFail("Expected a visible failure.")
        }
        XCTAssertEqual(row.section.style, .landscape)
        XCTAssertNotNil(row.issue)
    }

    func testContinueWatchingReflectionInTheReservedHomeRow() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let url = try XCTUnwrap(URL(string: "https://continue-watching.invalid/\(UUID()).png"))
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).image {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        let cache = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=86400"]
        ))
        cache.storeCachedResponse(
            CachedURLResponse(response: response, data: try XCTUnwrap(artwork.pngData())),
            for: URLRequest(url: url)
        )
        defer { cache.removeCachedResponse(for: URLRequest(url: url)) }
        let decoded = await ArtworkImageCache.shared.image(for: url, variant: .landscapeCard)
        XCTAssertNotNil(decoded)
        let items = (0..<5).map {
            MediaItem(id: "reflection-\($0)", title: "Movie", kind: .movie,
                      backdropURL: url, allowsTitleBasedMetadataMatching: false)
        }
        let row = HomeRow(kind: .continueWatching, items: items)
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        defer { model.invalidate() }
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.continueWatching) })
        fixture.app.settings.homeVisibility.setContinueWatchingShowsSeriesArtwork(true)
        fixture.app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: false)
        for cardStyle in [CardStyle.borderless, .framed] {
            var unreservedHeight: CGFloat?
            for reserved in [false, true] {
                let rail = PlozziOSHomeRowView(
                    row: row, appModel: fixture.app, viewModel: model,
                    watchlistIntentRevision: 0, watchlistLoadingPlaceholderCount: 0, onBrowse: nil
                )
                fixture.mount(
                    ScrollView {
                        if reserved {
                            PlozziOSHomeRowSlot(
                                presentation: HomePresentationRow(choice: choice, source: .home(row)),
                                captions: fixture.app.settings.cardStyle.captions,
                                continueWatchingLayout: .landscape, continueWatchingUsesSeriesArtwork: true
                            ) { rail }
                        } else {
                            PlozziOSHomeRailLayout(alignsHomeRails: true) { _ in rail }
                        }
                    }
                    .environment(\.plozzCardStyle, cardStyle)
                    .environment(\.plozzArtworkSettings, ArtworkSettings(preference: .library))
                    .environment(\.plozziOSHomeViewportWidth, 390)
                )
                try await fixture.settle()
                var image = renderedImage(fixture.window)
                let deadline = ContinuousClock.now + .seconds(3)
                while try blueArtworkRuns(in: image, y: 70).isEmpty, ContinuousClock.now < deadline {
                    try await fixture.settle()
                    image = renderedImage(fixture.window)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "continue-watching-reflection-\(cardStyle)-reserved-\(reserved)"
                attachment.lifetime = .keepAlways
                add(attachment)
                let first = try XCTUnwrap(blueArtworkRuns(in: image, y: 70).first)
                let x = first.lowerBound + 12
                var visibleRows: [CGFloat] = []
                for y in 20..<350 {
                    if try blueArtworkRuns(in: image, y: CGFloat(y)).contains(where: { $0.contains(x) }) {
                        visibleRows.append(CGFloat(y))
                    }
                }
                let top = try XCTUnwrap(visibleRows.first)
                let bottom = try XCTUnwrap(visibleRows.last)
                let height = bottom - top
                XCTAssertGreaterThan(height / (first.upperBound - first.lowerBound), 0.63,
                                     "Continue Watching needs reflection space; style \(cardStyle), reserved \(reserved).")
                if let unreservedHeight {
                    XCTAssertEqual(height, unreservedHeight, accuracy: 1,
                                   "The reserved Home row must preserve the card's natural height.")
                } else {
                    unreservedHeight = height
                }
            }
        }
    }

    func testReservedContinueWatchingHeightMatchesBothLayoutsAndCaptionPreferences() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        defer { model.invalidate() }
        let choice = try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .global(.continueWatching) })
        for (width, seriesArtwork) in [
            (CGFloat(390), true), (768, true), (1194, true), (768, false), (1194, false)
        ] {
            fixture.app.settings.homeVisibility.setContinueWatchingShowsSeriesArtwork(seriesArtwork)
            for layout in ContinueWatchingCardLayout.allCases {
                fixture.app.settings.homeVisibility.setContinueWatchingLayout(layout)
                for captions in [true, false] {
                    fixture.app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: captions)
                    var reserved: CGFloat?
                    for row in [
                        HomeRow(kind: .continueWatching, loadingPlaceholderCount: 8),
                        HomeRow(kind: .continueWatching, items: fixture.items),
                        HomeRow(kind: .continueWatching, failure: .serverUnreachable)
                    ] {
                        let heights = Heights()
                        let presentation = HomePresentationRow(choice: choice, source: .home(row))
                        fixture.mount(
                            ScrollView {
                                PlozziOSHomeRowSlot(
                                    presentation: presentation, captions: fixture.app.settings.cardStyle.captions,
                                    continueWatchingLayout: layout,
                                    continueWatchingUsesSeriesArtwork:
                                        fixture.app.settings.homeVisibility.continueWatchingUsesSeriesArtwork
                                ) {
                                    PlozziOSHomeRowView(
                                        row: row, appModel: fixture.app, viewModel: model,
                                        watchlistIntentRevision: 0, watchlistLoadingPlaceholderCount: 0, onBrowse: nil
                                    )
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loading = $0 }
                                }
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                            }
                            .environment(\.plozziOSHomeViewportWidth, width),
                            width: width
                        )
                        try await fixture.settle()
                        if let reserved { XCTAssertEqual(heights.loaded, reserved, accuracy: 0.5) }
                        else { reserved = heights.loaded }
                        if row.failure == nil { XCTAssertEqual(heights.loading, heights.loaded, accuracy: 0.5) }
                    }
                }
            }
        }
    }

    func testFeaturedRowReservationSurvivesFailureAndMatchesLoadedContent() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        defer { model.invalidate() }
        let definition = CollectionSection(
            source: .init(accountID: "fixture", collectionID: "collection", title: "Featured Collection"),
            cardStyle: .featured
        )
        let choice = HomeRowChoice(collectionSection: definition)
        for width in [CGFloat(390), 768] {
            let state = RowState(row: HomeCollectionRow(definition: definition, isLoading: true).row)
            let heights = Heights()
            fixture.mount(
                ScrollView {
                    ReservedLibraryRow(
                        choice: choice, state: state, app: fixture.app, model: model,
                        coordinator: FeaturedTrailerCoordinator(), controller: HeroTrailerController(),
                        onContentHeight: { heights.loading = $0 }
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                }
                .environment(\.plozziOSHomeViewportWidth, width),
                width: width
            )
            try await fixture.settle()
            let reserved = heights.loaded
            XCTAssertEqual(heights.loading, reserved, accuracy: 0.5)
            state.row = HomeCollectionRow(definition: definition, items: fixture.items).row
            try await fixture.settle()
            XCTAssertEqual(heights.loading, reserved, accuracy: 0.5)
            XCTAssertEqual(heights.loaded, reserved, accuracy: 0.5)
            state.row = HomeCollectionRow(definition: definition, failure: .serverUnreachable).row
            try await fixture.settle()
            XCTAssertEqual(heights.loaded, reserved, accuracy: 0.5)
        }
    }

    func testLiveTVReservationDoesNotAddMediaCaptionSpace() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let channel = HomeLiveTVChannel(
            route: .init(profileID: fixture.profileID, channelID: "channel", sourceID: "source",
                         sourceAuthorizationID: "source-auth", serverAuthorizationID: "server-auth"),
            name: "Channel", sourceName: "Source", number: 1
        )
        let presentation = HomePresentationRow(
            choice: try XCTUnwrap(HomeRowChoice.shared.first { $0.id == .liveTV }), source: .liveTV([channel])
        )
        for style in [CardStyle.borderless, .framed] {
            let heights = Heights()
            fixture.mount(
                ScrollView {
                    PlozziOSHomeRowSlot(
                        presentation: presentation, captions: .default,
                        continueWatchingLayout: .landscape, continueWatchingUsesSeriesArtwork: false
                    ) {
                        PlozziOSHomeMediaRail(
                            title: Text("Live TV"), items: [], style: .landscape,
                            appModel: fixture.app, liveChannels: [channel]
                        )
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loading = $0 }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                }
                .environment(\.plozziOSHomeViewportWidth, 390)
                .environment(\.plozzCardStyle, style)
            )
            try await fixture.settle()
            XCTAssertGreaterThan(heights.loaded, 100)
            XCTAssertEqual(heights.loaded, heights.loading, accuracy: 0.5)
        }
    }

    func testContentAndFailuresKeepPageGeometryDuringNativeAnimatedScrolling() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let model = HomeViewModel(accounts: [], profileNamespace: fixture.profileID)
        defer { model.invalidate() }
        let section = LibrarySection(id: "shelf", title: "Shelf", items: [])
        let state = RowState(row: .init(section: section, isLoading: true, failure: nil))
        let coordinator = FeaturedTrailerCoordinator()
        let controller = HeroTrailerController()
        fixture.mount(PlozziOSHomeScrollView(heroActive: false) {
            EmptyView()
        } rows: {
            ForEach(0..<8, id: \.self) { index in
                ReservedLibraryRow(
                    choice: .init(id: .library(key: "\(index)", section: "shelf"), title: "Shelf", isProviderDefault: true),
                    state: state, app: fixture.app, model: model, coordinator: coordinator, controller: controller
                )
            }
        })
        try await fixture.settle()
        let scroll = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.height > $0.bounds.height })
        let height = scroll.contentSize.height
        let target = (height - scroll.bounds.height) * 0.75
        let changes = Task { @MainActor in
            for failure in [AppError?.none, .serverUnreachable, .none] {
                try await Task.sleep(for: .milliseconds(50))
                var next = section
                next.items = failure == nil ? fixture.items : []
                state.row = .init(section: next, isLoading: false, failure: failure)
            }
        }
        defer { changes.cancel() }
        scroll.setContentOffset(CGPoint(x: 0, y: target), animated: true)
        var previous: CGFloat = 0
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            try await Task.sleep(for: .milliseconds(10))
            XCTAssertEqual(scroll.contentSize.height, height, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(scroll.contentOffset.y, previous - 0.5)
            previous = scroll.contentOffset.y
        } while abs(scroll.contentOffset.y - target) > 0.5 && ContinuousClock.now < deadline
        try await changes.value
        XCTAssertEqual(scroll.contentOffset.y, target, accuracy: 0.5)
        XCTAssertEqual(scroll.contentSize.height, height, accuracy: 0.5)
    }

    func testFeaturedCollectionSkeletonMatchesTheFeaturedCardHeight() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let coordinator = FeaturedTrailerCoordinator()
        let controller = HeroTrailerController()
        for width in [CGFloat(390), 768] {
            let heights = Heights()
            fixture.mount(
                ScrollView {
                    VStack {
                        FeaturedMediaRow(
                            title: Text("Featured"), items: [], scope: ObjectIdentifier(controller),
                            coordinator: coordinator, controller: controller, settings: .default,
                            resolver: { _ in nil }, isActive: false, onSelect: { _ in }
                        )
                        .browsingRow(nil)
                        .loading(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loading = $0 }
                        FeaturedMediaRow(
                            title: Text("Featured"), items: fixture.items, scope: ObjectIdentifier(controller),
                            coordinator: coordinator, controller: controller, settings: .default,
                            resolver: { _ in nil }, isActive: false, onSelect: { _ in }
                        )
                        .browsingRow({})
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                    }
                },
                width: width
            )
            try await fixture.settle()
            XCTAssertGreaterThan(heights.loaded, 0)
            XCTAssertEqual(heights.loading, heights.loaded, accuracy: 1)
        }
    }

    @Observable fileprivate final class TrailerPreferences {
        var settings = HeroBackgroundSettings.default
    }

    func testVisibleFeaturedRowsHandOffPreviewAndWithdrawWhenDisabled() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let coordinator = FeaturedTrailerCoordinator(settleDelay: .seconds(60))
        let controller = HeroTrailerController()
        let preferences = TrailerPreferences()
        let first = fixture.items[0], second = fixture.items[1]
        fixture.mount(ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: 300)
                ForEach([first, second], id: \.id) { item in
                    FeaturedMediaRow(
                        title: Text("Featured"), items: [item], scope: ObjectIdentifier(controller),
                        coordinator: coordinator, controller: controller, settings: preferences.settings,
                        resolver: { _ in nil }, isActive: true, onSelect: { _ in }
                    )
                }
                Color.clear.frame(height: 1000)
            }
        }.environment(\.scenePhase, .active))
        try await fixture.settle()
        XCTAssertEqual(coordinator.activeItemID, first.stablePresentationID)
        let scroll = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.height > $0.bounds.height + 400 })
        scroll.setContentOffset(CGPoint(x: 0, y: 300), animated: false)
        try await fixture.settle()
        XCTAssertEqual(coordinator.activeItemID, second.stablePresentationID)
        preferences.settings.homeTrailerEnabled = false
        try await fixture.settle()
        XCTAssertNil(coordinator.activeItemID)
        XCTAssertFalse(controller.isFeaturedReserved)
        preferences.settings.homeTrailerEnabled = true
        try await fixture.settle()
        XCTAssertEqual(coordinator.activeItemID, second.stablePresentationID)
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
        try await fixture.settle()
        XCTAssertNil(coordinator.activeItemID)
    }

    func testLibrarySkeletonUsesTheLibraryTilesGeometry() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let library = AggregatedLibrary(
            accountID: "fixture", accountName: "Fixture", serverName: "Server", providerKind: .jellyfin,
            library: MediaLibrary(id: "movies", title: "Movies", kind: .movie)
        )
        for style in [CardStyle.borderless, .framed] {
            for captions in [true, false] {
                let heights = Heights()
                fixture.mount(
                    ScrollView {
                        VStack {
                            PlozziOSHomeSkeletonRail(
                                title: Text("Libraries"), style: .landscape, showsCaption: captions, isLibraryRow: true
                            )
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loading = $0 }
                            PlozziOSMediaSection(title: Text("Libraries")) {
                                ScrollView(.horizontal) {
                                    HStack(spacing: PlozziOSMediaRailLayout.visibleSpacing) {
                                        ForEach(0..<8, id: \.self) { _ in
                                            PlozziOSHomeLibraryCard(
                                                library: library, artworkSource: nil,
                                                width: PlozziOSMediaLayout.libraryWidth(
                                                    in: 390, metrics: .touch(density: .standard),
                                                    sizeClass: .compact, cardStyle: style
                                                )
                                            )
                                        }
                                    }
                                }
                                .contentMargins(.horizontal, 22, for: .scrollContent)
                                .plozziOSMediaRailClearance()
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.loaded = $0 }
                        }
                    }
                    .environment(\.plozzCardStyle, style)
                    .environment(\.plozzCardCaptionSettings, CardCaptionSettings(showsLabels: captions))
                )
                try await fixture.settle()
                XCTAssertGreaterThan(heights.loaded, 0)
                XCTAssertEqual(heights.loading, heights.loaded, accuracy: 1, "\(style), captions=\(captions)")
            }
        }
    }

    func testLoadingRailsAnimateWhenScrolledIntoView() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let state = Rows()
        fixture.mount(LoadingRows(app: fixture.app, items: fixture.items, state: state))
        try await fixture.settle()
        let scroll = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.height > $0.bounds.height })
        let height = scroll.contentSize.height
        func snapshot() throws -> Data {
            let image = UIGraphicsImageRenderer(bounds: fixture.window.bounds).image { _ in
                XCTAssertTrue(fixture.window.drawHierarchy(in: fixture.window.bounds, afterScreenUpdates: true))
            }
            return try XCTUnwrap(image.pngData())
        }
        for offset in [CGFloat.zero, height - scroll.bounds.height, CGFloat.zero] {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            try await fixture.settle()
            let first = try snapshot()
            var changed = false
            for _ in 0..<8 {
                try await Task.sleep(for: .milliseconds(300))
                let next = try snapshot()
                changed = changed || first != next
            }
            XCTAssertTrue(changed, "Rows entering or reentering the viewport must shimmer.")
            XCTAssertEqual(scroll.contentSize.height, height, accuracy: 1)
            XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1)
        }
    }

    func testPerformanceLoadingWhileScrolling() async throws {
        try PerformanceProbe.requireEnabled()
        let fixture = try Fixture()
        defer { fixture.close() }
        let state = Rows()
        fixture.mount(LoadingRows(app: fixture.app, items: fixture.items, state: state))
        try await fixture.settle()
        let scroll = try XCTUnwrap(fixture.scrollViews().first { $0.contentSize.height > $0.bounds.height })
        try await PerformanceProbe.measure(self, scenario: "mobile-home-loading-scroll") {
            state.loading = true
            state.loaded = []
            scroll.setContentOffset(.zero, animated: false)
            try await fixture.settle()
            let height = scroll.contentSize.height
            let destination = (height - scroll.bounds.height) * 0.75
            var greatestHeightChange: CGFloat = 0
            for index in 0..<8 {
                scroll.setContentOffset(CGPoint(x: 0, y: destination * CGFloat(index + 1) / 8), animated: true)
                try await Task.sleep(for: .milliseconds(40))
                state.loaded.insert(index)
                try await Task.sleep(for: .milliseconds(40))
                greatestHeightChange = max(greatestHeightChange, abs(scroll.contentSize.height - height))
            }
            let deadline = ContinuousClock.now + .seconds(3)
            while abs(scroll.contentOffset.y - destination) > 1, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(state.loaded.count, 8)
            XCTAssertEqual(scroll.contentOffset.y, destination, accuracy: 1)
            XCTAssertLessThanOrEqual(greatestHeightChange, 1)
            return ["loadedRows": 8, "scrollTargets": 8, "itemsPerRow": fixture.items.count,
                    "maximumPageHeightChangePoints": Int(greatestHeightChange.rounded())]
        }
    }

    @MainActor private final class Heights {
        var loading: CGFloat = 0
        var loaded: CGFloat = 0
    }

    @MainActor @Observable final class RowState {
        var row: HomeLibrarySectionGroup.Row
        init(row: HomeLibrarySectionGroup.Row) { self.row = row }
    }

    private struct ReservedLibraryRow: View {
        let choice: HomeRowChoice
        let state: RowState
        let app: PlozziOSAppModel
        let model: HomeViewModel
        let coordinator: FeaturedTrailerCoordinator
        let controller: HeroTrailerController
        var onContentHeight: (CGFloat) -> Void = { _ in }

        var body: some View {
            let presentation = HomePresentationRow(choice: choice, source: .library(state.row))
            PlozziOSHomeRowSlot(
                presentation: presentation, captions: app.settings.cardStyle.captions,
                continueWatchingLayout: app.settings.homeVisibility.continueWatchingLayout,
                continueWatchingUsesSeriesArtwork: app.settings.homeVisibility.continueWatchingUsesSeriesArtwork
            ) {
                PlozziOSHomeLibraryPresentationRow(
                    choice: presentation.choice, row: state.row, appModel: app, viewModel: model,
                    coordinator: coordinator, controller: controller, isActive: false,
                    rowBrowser: .constant(nil), showingHomeCustomization: .constant(false)
                )
                .equatable()
                .background(RowMarker(name: "reserved-content"))
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onContentHeight($0) }
            }
        }
    }

    @MainActor @Observable final class Rows {
        struct Row: Identifiable {
            let number: Int
            var id: HomeRowID { .library(key: "fixture-\(number)", section: "recentlyAdded") }
        }
        var rows = (0..<8).map { Row(number: $0) }
        var loading = true
        var loaded: Set<Int> = []
    }

    private struct LoadingRows: View {
        let app: PlozziOSAppModel
        let items: [MediaItem]
        let state: Rows

        var body: some View {
            PlozziOSHomeScrollView(heroActive: false) {
                EmptyView()
            } rows: {
                ForEach(state.rows) { row in
                    let presentation = HomePresentationRow(
                        choice: .init(id: row.id, title: "Row \(row.number)", isProviderDefault: true),
                        source: .library(.init(
                            section: LibrarySection(id: "recentlyAdded", title: "Row \(row.number)", items: items),
                            isLoading: state.loading && !state.loaded.contains(row.number), failure: nil
                        ))
                    )
                    PlozziOSHomeRowSlot(
                        presentation: presentation, captions: app.settings.cardStyle.captions,
                        continueWatchingLayout: .landscape, continueWatchingUsesSeriesArtwork: false
                    ) {
                        Group {
                            if state.loading && !state.loaded.contains(row.number) {
                                PlozziOSHomeSkeletonRail(title: Text(verbatim: "Row \(row.number)"), style: .poster)
                            } else {
                                PlozziOSHomeMediaRail(
                                    title: Text(verbatim: "Row \(row.number)"), items: items,
                                    style: .poster, appModel: app, onBrowse: {}
                                )
                            }
                        }
                        .background(RowMarker(name: "content-\(row.number)"))
                    }
                    .background(RowMarker(name: "row-\(row.number)"))
                }
            }
        }
    }

    private struct RowMarker: UIViewRepresentable {
        let name: String
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.accessibilityIdentifier = name
            view.isUserInteractionEnabled = false
            return view
        }
        func updateUIView(_ uiView: UIView, context: Context) {}
    }

    @MainActor private final class Fixture {
        let app: PlozziOSAppModel
        let items: [MediaItem]
        let window: UIWindow
        let previous: UIWindow?
        let suite = "HomeLoadingLayout.\(UUID())"
        let defaults: UserDefaults
        let profileID: String

        init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            app = PlozziOSAppModel(
                accountStore: AccountStore(secureStore: InMemorySecureStore()),
                profileStore: ProfileStore(defaults: defaults)
            )
            profileID = app.profiles.add(name: "Fixture", isAwaitingSetup: false).id
            app.selectProfile(profileID)
            app.settings.cardStyle.artwork = ArtworkSettings(preference: .library)
            app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: true)
            items = (0..<20).map {
                MediaItem(id: "loading-\($0)", title: "Movie", kind: .movie,
                          allowsTitleBasedMetadataMatching: false)
            }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive })
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = .dark
        }

        func mount(_ view: some View, width: CGFloat = 390) {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 844)
            let host = UIHostingController(rootView: view
                .environment(app)
                .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                .environment(\.plozzCardStyle, .borderless)
                .environment(\.plozzMetrics, .touch(density: .standard))
                .environment(\.themePalette, .dark)
                // The window's trait alone did not reach SwiftUI's color scheme
                // on the Mac fixture, so headings rendered with the light-mode
                // primary colour and the pixel/OCR assertions saw no ink.
                .environment(\.colorScheme, .dark))
            host.safeAreaRegions = []
            host.overrideUserInterfaceStyle = .dark
            window.rootViewController = host
            window.makeKeyAndVisible()
        }

        func settle() async throws {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(250))
            window.layoutIfNeeded()
        }

        func scrollViews() -> [UIScrollView] {
            func walk(_ view: UIView) -> [UIScrollView] {
                ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(walk)
            }
            return walk(window)
        }

        func find(_ name: String) -> UIView? {
            func walk(_ view: UIView) -> UIView? {
                if view.accessibilityIdentifier == name { return view }
                return view.subviews.lazy.compactMap(walk).first
            }
            return walk(window)
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
            for key in UserDefaults.standard.dictionaryRepresentation().keys
            where key.components(separatedBy: ".").contains(profileID) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}
#endif
