import Foundation
import XCTest
@testable import CoreModels

final class SettingsSearchTests: XCTestCase {
    private let index = SettingsSearchIndex(
        entries: SettingsSearchCatalog.entries, locale: Locale(identifier: "en_US")
    )

    func testProviderNamesRemainVerbatimAndSearchableInEveryLocale() throws {
        let names = HeroDiscoverySource.allCases.map { ("hero-discovery-\($0.rawValue)", $0.displayName) }
            + RatingSource.allCases.map { ("rating-source-\($0.rawValue)", $0.displayName) }
        for locale in ["en_US", "fr", "ar"].map(Locale.init(identifier:)) {
            let localizedIndex = SettingsSearchIndex(entries: SettingsSearchCatalog.entries, locale: locale)
            for (id, name) in names {
                let entry = try XCTUnwrap(SettingsSearchCatalog.entry(id: id))
                guard case .verbatim(let value) = entry.title else {
                    return XCTFail("\(id) must not send a provider name through a translation key.")
                }
                XCTAssertEqual(value, name)
                XCTAssertEqual(entry.title.resolved(locale: locale), name)
                XCTAssertTrue(localizedIndex.results(for: name).contains { $0.id == id }, "\(id): \(name)")
            }
            XCTAssertEqual(SettingsSearchPage.seerr.path.map { $0.resolved(locale: locale) }, ["Seerr"])
        }
        let theme = try XCTUnwrap(SettingsSearchCatalog.entry(id: "theme"))
        guard case .localized = theme.title else {
            return XCTFail("App-owned copy must retain its localized resource.")
        }
    }

    func testSubtitleProviderAndChannelScheduleSearchReachTheirOwnControls() {
        for (query, id, page) in [
            ("OpenSubtitles", "subtitle-opensubtitles", SettingsSearchPage.subtitles),
            ("Sync Auto-Generated Plozz Channels", "sync-channel-schedules", .sync)
        ] {
            XCTAssertTrue(index.results(for: query).contains { $0.page == page && $0.anchorID == id })
        }
    }

    func testPlainLanguageAndPlayerTerminologyFindEquivalentControls() {
        let queries = [
            "anime intros behavior": "skip-rule-intro-anime",
            "anime credits behavior": "skip-rule-credits-anime",
            "make subtitles bigger": "subtitle-size",
            "captions hard to read": "subtitle-size",
            "streaming cache": "read-ahead",
            "landscape lock": "player-orientation",
            "background playback": "background-audio",
            "floating window": "automatic-pip",
            "start pip automatically": "automatic-pip",
            "forward skip": "skip-forward",
            "backward skip": "skip-backward",
            "hide player controls": "auto-hide-controls",
            "player controls timeout": "auto-hide-delay",
            "show controls on tap": "show-controls-on-tap",
            "show poster titles": "card-labels",
            "show external ratings": "detail-ratings",
            "bottom of video": "subtitle-reference",
            "bottom of screen": "subtitle-reference",
            "vertical offset": "subtitle-position",
            "position on screen": "subtitle-position",
            "auto move away from controls": "subtitle-avoid-controls",
            "live auto move away from controls": "live-subtitle-avoid-controls"
        ]
        for (query, id) in queries {
            XCTAssertEqual(index.results(for: query).first?.id, id, query)
        }
        XCTAssertEqual(
            Set(index.results(for: "continuous playback").map(\.id)),
            ["autoplay-next-episode", "autoplay-next-playlist"]
        )
    }

    func testExactTitlesOutrankRelatedTermsAndResultsAreStable() {
        XCTAssertEqual(index.results(for: "Theme").first?.id, "theme")
        XCTAssertEqual(index.results(for: "Subtitle language").first?.id, "subtitle-language")
        XCTAssertEqual(index.results(for: "subtitles"), index.results(for: "subtitles"))
        XCTAssertEqual(index.results(for: "rewind").first?.id, "resume-rewind")
    }

    func testPublicMetaDBPreferencesFindTheirAccountNotCrossServerSync() throws {
        let locale = Locale(identifier: "en_US")
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet, .television] {
            let index = SettingsSearchIndex(entries: SettingsSearchCatalog.entries(on: platform), locale: locale)
            for (query, expected) in [
                ("PublicMetaDB API key", "publicmetadb-account"),
                ("PublicMetaDB report playback", "tracker-enabled-publicmetadb"),
                ("PublicMetaDB enable tracker", "tracker-enabled-publicmetadb")
            ] {
                let result = index.results(for: query).first
                XCTAssertEqual(result?.id, expected, query)
                XCTAssertEqual(result?.destinationPath(on: platform).map { $0.resolved(locale: locale) },
                               ["Trackers", "PublicMetaDB"])
            }
            XCTAssertEqual(Set(SettingsSearchCatalog.entries(on: platform).filter { $0.page == .publicMetaDB }.map(\.id)),
                           ["publicmetadb-account", "tracker-enabled-publicmetadb"])
            for page: SettingsSearchPage in [.trakt, .simkl, .wetrakr, .anilist, .myanimelist, .lastfm] {
                let account = try XCTUnwrap(page.trackerAccount)
                let result = index.results(for: "\(account.name) enable tracker").first
                if page == .lastfm && platform != .television {
                    XCTAssertNotEqual(result?.page, .lastfm)
                } else {
                    XCTAssertEqual(result?.page, page)
                }
            }
        }
    }

    func testMDBListSearchRoutesToSpecificTrackerControlsAndExcludesKids() throws {
        let locale = Locale(identifier: "en_US")
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet, .television] {
            let search = SettingsSearchIndex(entries: SettingsSearchCatalog.entries(on: platform), locale: locale)
            for (query, target) in [
                ("MDBList", "mdblist-account"), ("MDBList watchlist", "mdblist-watchlist"),
                ("MDBList track playback", "tracker-enabled-mdblist"), ("MDBList refresh lists", "mdblist-refresh")
            ] {
                let match = try XCTUnwrap(search.results(for: query).first, query)
                XCTAssertEqual(match.anchorID, target, query)
                XCTAssertEqual(match.destinationPage(on: platform).trackerAccount?.rowID, "mdblist")
                XCTAssertEqual(match.destinationPath(on: platform).map { $0.resolved(locale: locale) }, ["Trackers", "MDBList"])
            }
            XCTAssertFalse(search.results(for: "MDBList manage lists").contains { $0.page == .mdbList })
            XCTAssertFalse(SettingsSearchCatalog.entries(on: platform, isKids: true).contains { $0.page == .mdbList })
        }
    }

    func testHeroFindsItsOwnPageBeforeTheDetailBackground() {
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet, .television] {
            let index = SettingsSearchIndex(
                entries: SettingsSearchCatalog.entries(on: platform), locale: Locale(identifier: "en_US")
            )
            for query in ["hero", "hero settings", "show hero", "disable hero", "home banner", "spotlight"] {
                let result = index.results(for: query).first
                XCTAssertEqual(result?.id, "hero-enabled", query)
                XCTAssertEqual(result?.destinationPage(on: platform), .hero, query)
            }
            XCTAssertTrue(index.results(for: "hero").contains { $0.id == "detail-background" })
        }
    }

    func testMinorTyposPrefixesAndAccents() {
        XCTAssertEqual(index.results(for: "subtitel size").first?.id, "subtitle-size")
        XCTAssertEqual(index.results(for: "GRÁDIENT BACK").first?.id, "gradient-backgrounds")
        XCTAssertEqual(index.results(for: "landscap lock").first?.id, "player-orientation")
    }

    func testEmptyAndUnsupportedQueriesDoNotInventCapabilities() {
        for query in ["", "   ", "!?...", "how do I", "AI upscaling", "teletext"] {
            XCTAssertTrue(index.results(for: query).isEmpty, query)
        }

        XCTAssertTrue(index.results(for: String(repeating: "z", count: 10_000)).isEmpty)
    }

    func testHDMIPassthroughOnlyFindsTheReceiverSettingOnTV() {
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet, .television] {
            let search = SettingsSearchIndex(entries: SettingsSearchCatalog.entries(on: platform), locale: Locale(identifier: "en_US"))
            for query in ["passthrough", "bitstream", "TrueHD"] {
                XCTAssertEqual(search.results(for: query).first?.id, platform == .television ? "hdmi-audio-passthrough" : nil)
            }
            XCTAssertEqual(search.results(for: "Prefer lossless audio").first?.id, "lossless-audio")
        }
    }

    func testDownloadTracksFindQualityWithoutAdvertisingRemovedSwitches() {
        XCTAssertNil(SettingsSearchCatalog.entry(id: "downloads-audio"))
        XCTAssertNil(SettingsSearchCatalog.entry(id: "downloads-subtitles"))
        let mobile = SettingsSearchIndex(
            entries: SettingsSearchCatalog.entries(on: .phone), locale: Locale(identifier: "en_US")
        )
        for query in ["download audio tracks", "download subtitles", "download original"] {
            XCTAssertTrue(mobile.results(for: query).contains { $0.id == "downloads-quality" }, query)
        }
    }

    func testSeasonOrShowCompletionRemainsSearchableAsBatchNotifications() throws {
        let entry = try XCTUnwrap(SettingsSearchCatalog.entry(id: "downloads-notify-batch"))
        XCTAssertEqual(entry.title.resolved(locale: Locale(identifier: "en_US")), "Season or Show Complete")
        let mobile = SettingsSearchIndex(
            entries: SettingsSearchCatalog.entries(on: .phone), locale: Locale(identifier: "en_US")
        )
        for query in ["season complete", "show complete", "batch notification"] {
            XCTAssertTrue(mobile.results(for: query).contains { $0.id == entry.id }, query)
        }
    }

    func testCatalogIdentityAndPlatformRoutes() {
        let entries = SettingsSearchCatalog.entries
        XCTAssertEqual(entries.count, Set(entries.map(\.id)).count)
        XCTAssertTrue(entries.allSatisfy { SettingsSearchCatalog.entry(id: $0.id) == $0 })
        let phone = Set(SettingsSearchCatalog.entries(on: .phone).map(\.id))
        let tablet = Set(SettingsSearchCatalog.entries(on: .tablet).map(\.id))
        let tv = Set(SettingsSearchCatalog.entries(on: .television).map(\.id))
        XCTAssertTrue(phone.contains("player-orientation"))
        XCTAssertFalse(tablet.contains("player-orientation"))
        XCTAssertTrue(tablet.contains("background-audio"))
        XCTAssertFalse(tv.contains("background-audio"))
        XCTAssertTrue(phone.contains("automatic-pip"))
        XCTAssertTrue(tablet.contains("automatic-pip"))
        XCTAssertFalse(tv.contains("automatic-pip"))
        XCTAssertTrue(tv.contains("card-focus"))
        XCTAssertFalse(phone.contains("card-focus"))
        XCTAssertFalse(phone.contains("navigation-layout"))
        // Only Apple TV has the glass guide and its settings; iPhone and iPad keep the channel-name cleanup it replaces.
        for id in ["guide-display", "guide-density", "guide-wallpaper", "channel-filter-style"] {
            XCTAssertTrue(tv.contains(id), id)
            XCTAssertFalse(phone.contains(id) || tablet.contains(id), id)
        }
        XCTAssertTrue(phone.contains("live-clean-channel-names") && tablet.contains("live-clean-channel-names"))
        XCTAssertFalse(tv.contains("live-clean-channel-names"))
        XCTAssertTrue(tv.contains("combine-duplicates"))
        XCTAssertFalse(phone.contains("combine-duplicates") || tablet.contains("combine-duplicates"))
        // Apple TV opens to its guide; only iPhone and iPad have a category directory to start on.
        XCTAssertTrue(phone.contains("live-start") && tablet.contains("live-start"))
        XCTAssertFalse(tv.contains("live-start"))
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet, .television] {
            XCTAssertEqual(SettingsSearchCatalog.entry(id: "subtitle-remember")?.destinationPage(on: platform), .subtitles)
            XCTAssertEqual(SettingsSearchCatalog.entry(id: "cross-server-watch-sync")?.destinationPage(on: platform), .trackers)
        }
    }

    func testRowStyleSearchIsSeparateFromHeroAndOnlyAvailableOnTV() {
        let targets = [
            "home-layout", "showcase-logo-size", "showcase-text-size", "showcase-ratings",
            "showcase-age", "showcase-rating-count", "showcase-discovery-row"
        ]
        let television = SettingsSearchCatalog.entries(on: .television)
        for id in targets {
            XCTAssertEqual(television.first { $0.id == id }?.page, .homeRowStyle, id)
            XCTAssertFalse(SettingsSearchCatalog.carouselHeroTargets.contains(id), id)
            for platform: SettingsSearchEntry.Platform in [.phone, .tablet] {
                XCTAssertFalse(SettingsSearchCatalog.entries(on: platform).contains { $0.id == id }, id)
            }
        }
        XCTAssertEqual(SettingsSearchCatalog.entry(id: "hero-ratings")?.page, .heroRatings)
        XCTAssertEqual(SettingsSearchCatalog.entry(id: "hero-enabled")?.page, .hero)
        XCTAssertEqual(SettingsSearchCatalog.entry(id: "home-row-style")?.page, .home)
    }

    func testHomeSearchFollowsThePlatformHierarchyAndFindsRowActions() throws {
        let locale = Locale(identifier: "en_US")
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet, .television] {
            let home = platform == .television ? ["Customize Home"] : ["Edit Home"]
            let rows = platform == .television ? home : home + ["Home options"]
            let search = SettingsSearchIndex(entries: SettingsSearchCatalog.entries(on: platform), locale: locale)
            for (query, id, path) in [
                ("Customize Home", "home-rows", home), ("Add row", "home-row-add", home),
                ("Shuffle rows", "home-row-order", rows), ("Shuffle daily", "home-row-order", rows),
                ("Row order", "home-row-order", rows),
                ("Row preset", "home-row-preset", rows), ("Hero", "hero-enabled", home + ["Hero"])
            ] {
                let result = try XCTUnwrap(search.results(for: query).first)
                XCTAssertEqual(result.id, id, query)
                XCTAssertEqual(result.destinationPath(on: platform).map { $0.resolved(locale: locale) }, path, query)
            }
        }
    }

    func testMobileSearchSeparatesLibraryTabsFromLibraryContent() throws {
        let locale = Locale(identifier: "en_US")
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet] {
            let search = SettingsSearchIndex(entries: SettingsSearchCatalog.entries(on: platform), locale: locale)
            for (query, id, page, path) in [
                ("Library tabs", "library-tab-layout", SettingsSearchPage.navigation, ["App navigation"]),
                ("Add tab", "navigation-add-tab", .navigation, ["App navigation"]),
                ("Edit library", "edit-library", .libraries, ["Sources", "Edit library"]),
                ("Collection covers", "library-covers", .libraries, ["Sources", "Edit library"]),
                ("Show content ratings", "content-ratings", .allScreens, ["Ratings & spoilers"])
            ] {
                let result = try XCTUnwrap(search.results(for: query).first)
                XCTAssertEqual(result.id, id, query)
                XCTAssertEqual(result.destinationPage(on: platform), page, query)
                XCTAssertEqual(result.destinationPath(on: platform).map { $0.resolved(locale: locale) }, path, query)
            }
        }
        let television = SettingsSearchCatalog.entries(on: .television)
        XCTAssertFalse(television.contains { ["navigation-add-tab", "edit-library"].contains($0.id) })
        XCTAssertEqual(television.first { $0.id == "library-tab-layout" }?.destinationPage(on: .television), .libraries)
    }

    func testModelBackedFamiliesAreExhaustive() {
        for source in RatingSource.allCases {
            XCTAssertEqual(
                SettingsSearchCatalog.entry(id: "rating-source-\(source.rawValue)")?.page, .detailRatingSources
            )
        }
        for view in CardCaptionView.customizableCases {
            XCTAssertEqual(
                SettingsSearchCatalog.entry(id: "card-label-view-\(view.rawValue)")?.cardCaptionView, view
            )
        }
        for area in ArtworkArea.allCases {
            XCTAssertNotNil(SettingsSearchCatalog.entry(id: "artwork-view-\(area.rawValue)"))
        }
        for category in SubtitleContentCategory.allCases where category != .other {
            for prefix in ["audio-language", "subtitle-default", "skip-content"] {
                XCTAssertEqual(
                    SettingsSearchCatalog.entry(id: "\(prefix)-\(category.rawValue)")?.contentCategory, category
                )
            }
            for kind in MediaSegment.Kind.skippable {
                for suffix in ["", "-delay"] {
                    let entry = SettingsSearchCatalog.entry(id: "skip-rule-\(kind.rawValue)-\(category.rawValue)\(suffix)")
                    XCTAssertEqual(entry?.skipKind, kind)
                    XCTAssertEqual(entry?.contentCategory, category)
                }
            }
        }
        for source in HeroSourceKind.allCases {
            XCTAssertNotNil(SettingsSearchCatalog.entry(id: "hero-source-\(source.rawValue)"))
        }
        for source in HeroDiscoverySource.allCases {
            XCTAssertNotNil(SettingsSearchCatalog.entry(id: "hero-discovery-\(source.rawValue)"))
        }
    }

    func testLiveSubtitleStylesReuseAnchorsWithoutOfferingDualTracks() {
        let regular = SettingsSearchCatalog.entries.filter {
            $0.page == .subtitleStyle && $0.subtitlePage != .dual && $0.id != "file-ass-override"
        }
        let live = SettingsSearchCatalog.entries.filter { $0.page == .liveSubtitleStyle }
        XCTAssertEqual(live.count, regular.count)
        for entry in regular {
            let variant = SettingsSearchCatalog.entry(id: "live-\(entry.id)")
            XCTAssertEqual(variant?.anchorID, entry.anchorID)
            XCTAssertEqual(variant?.subtitlePage, entry.subtitlePage)
            XCTAssertEqual(variant?.platform, entry.platform)
            XCTAssertEqual(variant?.minimumOSVersion, entry.minimumOSVersion)
        }
        XCTAssertFalse(live.contains { $0.subtitlePage == .dual })
        XCTAssertEqual(SettingsSearchCatalog.entry(id: "file-ass-override")?.subtitlePage, .formatting)
        XCTAssertNil(SettingsSearchCatalog.entry(id: "live-file-ass-override"))
        XCTAssertEqual(index.results(for: "live subtitles size").first?.id, "live-subtitle-size")
        XCTAssertEqual(index.results(for: "subtitle size").first?.id, "subtitle-size")
    }

    func testCustomQualityKeepsNetworkContextsDistinct() {
        for network in SettingsSearchQualityNetwork.allCases {
            for field in ["height", "bitrate"] {
                let entry = SettingsSearchCatalog.entry(id: "quality-custom-\(field)-\(network.rawValue)")
                XCTAssertEqual(entry?.qualityNetwork, network)
                XCTAssertEqual(entry?.anchorID, "quality-custom-\(field)")
                XCTAssertEqual(entry?.platform, .mobile)
            }
        }
        XCTAssertTrue(index.results(for: "anime skip delay").contains {
            $0.skipKind != nil && $0.contentCategory == .anime && $0.id.hasSuffix("-delay")
        })
        XCTAssertTrue(index.results(for: "cellular bitrate").contains { $0.qualityNetwork == .cellular })
    }

    func testHouseholdSettingsAndOSCapabilitiesStayRestricted() {
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet, .television] {
            for entry in SettingsSearchCatalog.entries where entry.requiresAdultProfile {
                XCTAssertFalse(entry.isAvailable(on: platform, osVersion: 27, isKids: true), entry.id)
            }
        }
        for id in ["spatial-audio", "spatial-layout", "dolby-fel"] {
            XCTAssertNil(SettingsSearchCatalog.entry(id: id))
        }
        XCTAssertTrue(SettingsSearchPage.accountLibraries.requiresParentalAuthorization)
        XCTAssertTrue(SettingsSearchPage.profileSettings.requiresParentalAuthorization)
        XCTAssertFalse(SettingsSearchPage.profileAppearance.requiresParentalAuthorization)
    }

    func testCircadianSearchIdentifiesPrerequisitesWithoutChangingSettings() {
        XCTAssertEqual(
            Set(SettingsSearchCatalog.circadianScheduleFallbacks(isEnabled: false, mode: .manual)),
            Set(SettingsSearchCatalog.targets(on: .circadian))
        )
        XCTAssertEqual(
            Set(SettingsSearchCatalog.circadianScheduleFallbacks(isEnabled: true, mode: .solar)),
            ["circadian-on", "circadian-off"]
        )
        XCTAssertEqual(
            Set(SettingsSearchCatalog.circadianScheduleFallbacks(isEnabled: true, mode: .manual)),
            ["circadian-region"]
        )
        XCTAssertEqual(
            Set(SettingsSearchCatalog.circadianScheduleFallbacks(isEnabled: true, mode: .alwaysOn)),
            ["circadian-region", "circadian-on", "circadian-off", "circadian-fade"]
        )
    }

    func testLiveTVSettingsOnlyMobileShowsStaySearchableThere() {
        for id in ["live-preview-after", "live-favorites-only", "live-guide-only"] {
            XCTAssertEqual(SettingsSearchCatalog.entry(id: id)?.platform, .mobile, id)
            XCTAssertTrue(SettingsSearchCatalog.entries(on: .phone).contains { $0.id == id }, id)
            XCTAssertFalse(SettingsSearchCatalog.entries(on: .television).contains { $0.id == id }, id)
        }
    }

    func testSchedulesDirectRequiresFeatureFlagAndTelevisionPlatform() {
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet, .television] {
            XCTAssertFalse(
                SettingsSearchCatalog.entries(on: platform, featureFlags: .productionDefault)
                    .contains { $0.id == "schedules-direct" },
                "Schedules Direct must stay hidden under productionDefault on \(platform)"
            )
        }
        var enabled = RuntimeFeatureFlags.productionDefault
        enabled.set(.schedulesDirect, enabled: true)
        XCTAssertTrue(
            SettingsSearchCatalog.entries(on: .television, featureFlags: enabled)
                .contains { $0.id == "schedules-direct" }
        )
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet] {
            XCTAssertFalse(
                SettingsSearchCatalog.entries(on: platform, featureFlags: enabled)
                    .contains { $0.id == "schedules-direct" }
            )
        }
    }

    func testMyChannelsEntryIsSearchableOnTelevisionOnly() throws {
        let tvEntries = SettingsSearchCatalog.entries(on: .television)
        XCTAssertTrue(tvEntries.contains { $0.id == "live-tv-my-channels" })
        for platform: SettingsSearchEntry.Platform in [.phone, .tablet] {
            XCTAssertFalse(SettingsSearchCatalog.entries(on: platform).contains { $0.id == "live-tv-my-channels" })
        }
        let tvIndex = SettingsSearchIndex(entries: tvEntries, locale: Locale(identifier: "en_US"))
        let match = try XCTUnwrap(tvIndex.results(for: "My Channels").first)
        XCTAssertEqual(match.id, "live-tv-my-channels")
        XCTAssertEqual(match.page, .liveTV)
        XCTAssertTrue(tvIndex.results(for: "live tv lineup").contains { $0.id == "live-tv-my-channels" })
    }

    func testPreferredQueryTermsParticipateInCandidateMatching() {
        let entry = SettingsSearchEntry(
            "example", page: .playback, title: "Example", keywords: "ordinary",
            preferredQueries: ["alternative terminology"]
        )
        let local = SettingsSearchIndex(entries: [entry], locale: Locale(identifier: "en_US"))
        XCTAssertEqual(local.results(for: "alternative terminology").map(\.id), ["example"])
    }
}
