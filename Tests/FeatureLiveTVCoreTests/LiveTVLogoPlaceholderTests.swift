import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// The playlist provider's own logo is never drawn. The logo a channel draws is the user's choice, a TMDB/Wikidata match, a
/// guide (XMLTV) icon that is measured crisp and not a placeholder, or else the channel's name.
@MainActor
final class LiveTVLogoPlaceholderTests: XCTestCase {
    private func channel(
        _ id: String, _ name: String, guide: String? = nil, provider: String? = nil, source: String = "playlist-1"
    ) -> LiveTVChannel {
        .init(
            id: id, number: 1, name: name, category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: "",
            logoURL: provider.flatMap(URL.init(string:)), playlistSourceID: source,
            guideLogoURL: guide.flatMap(URL.init(string:))
        )
    }

    private let flag = "https://cdn.example/flags/ca.png"

    private func lineup() -> [LiveTVChannel] {
        ["ALPHA", "BRAVO", "CHARLIE", "DELTA", "ECHO"].enumerated().map { channel("f\($0.offset + 1)", "CA EN: \($0.element) HD", guide: flag) }
            + [
                channel("cbc1", "CA EN: CBC CALGARY HD", guide: "https://cdn.example/cbc.png"),
                channel("cbc2", "CA EN: CBC EDMONTON HD", guide: "https://cdn.example/cbc.png"),
                channel("cbc3", "CA EN: CBC MONTREAL", guide: "https://cdn.example/cbc.png"),
                channel("solo", "CA EN: UNIQUE", guide: "https://cdn.example/unique.png")
            ]
    }

    private func makeService(measure: @escaping @Sendable (URL) async -> LiveTVLogoSize?) -> LiveTVChannelLogoService {
        let tmp = FileManager.default.temporaryDirectory
        return LiveTVChannelLogoService(
            store: LiveTVChannelLogoStore(fileURL: tmp.appendingPathComponent("ph-\(UUID().uuidString).json")),
            directory: .init(fileURL: tmp.appendingPathComponent("n-\(UUID().uuidString).json"), fetch: { _ in Data() }),
            wikidata: .init(fileURL: tmp.appendingPathComponent("w-\(UUID().uuidString).json"), fetch: { _ in (Data(), 500) }),
            accessProvider: { .disabled },
            measureGuideIcon: measure
        )
    }

    /// A model whose logos have been resolved and whose guide icons are measured.
    private func resolvedModel(
        _ channels: [LiveTVChannel], service: LiveTVChannelLogoService? = nil,
        measure: @escaping @Sendable (URL) async -> LiveTVLogoSize? = { _ in .raster(width: 1_000, height: 400) }
    ) async throws -> LiveTVModel {
        let model = LiveTVModel(channels: channels, logoService: service ?? makeService(measure: measure))
        model.resolveLogos()
        for _ in 0..<400 where model.isResolvingLogos { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(model.isResolvingLogos, "the logo run finished")
        return model
    }

    func testAGuideIconSharedByFiveBrandsIsAPlaceholderAndTheChannelDrawsItsName() async throws {
        let model = try await resolvedModel(lineup())
        XCTAssertNil(model.effectiveLogoURL(for: lineup()[0]))
        XCTAssertNil(model.placeholderScreeningKey(for: lineup()[0]))
    }

    /// The guide's rows draw station marks rebuilt only when the artwork revision moves and `didResolveArtworkChoices` is posted;
    /// guide icons that became drawable must do both, or every row keeps drawing its name.
    func testGuideIconsThatBecomeDrawableTellTheGuideRowsOnce() async throws {
        let service = makeService { _ in .raster(width: 1_000, height: 400) }
        let before = service.store.artworkChoicesRevision
        let notified = expectation(forNotification: LiveTVChannelLogoStore.didResolveArtworkChoices, object: service.store)
        let solo = channel("solo", "CA EN: UNIQUE", guide: "https://cdn.example/unique.png")
        let model = try await resolvedModel([solo], service: service)
        await fulfillment(of: [notified], timeout: 5)
        XCTAssertEqual(model.effectiveLogoURL(for: solo)?.absoluteString, "https://cdn.example/unique.png")
        XCTAssertGreaterThan(service.store.artworkChoicesRevision, before, "the station marks re-read what each row draws")

        // Nothing newly drawable (a relaunch's second pass over the same icons): no revision change.
        let settled = service.store.artworkChoicesRevision
        _ = try await resolvedModel([solo], service: service)
        XCTAssertEqual(service.store.artworkChoicesRevision, settled)
    }

    func testAChannelWithOnlyAProviderLogoDrawsItsName() async throws {
        let only = channel("p", "CA EN: UNIQUE", provider: "https://cdn.example/provider.png")
        let model = try await resolvedModel([only])
        XCTAssertNil(model.effectiveLogoURL(for: only))
        XCTAssertNil(only.displayedLogoURL)
    }

    func testProviderLogosAreNeverDownloadedMeasuredOrScreened() async throws {
        let measured = MeasuredURLs()
        let only = channel("p", "CA EN: UNIQUE", provider: "https://cdn.example/provider.png")
        _ = try await resolvedModel([only]) { url in measured.add(url); return .vector }
        XCTAssertTrue(measured.urls.isEmpty)
        let crowd = (1...4).map { channel("c\($0)", "BRAND \($0)", provider: flag) }
        XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: crowd).isEmpty, "provider logos take no part in placeholder screening")
    }

    /// Sizes measured in an earlier session make an icon drawable at once, before anything measures: the sync-time writer plans the
    /// guide's station marks at launch, before Live TV is opened. A soft or unmeasurable stored size, or a placeholder, still is not.
    func testAGuideIconMeasuredInAnEarlierSessionIsDrawableBeforeAnythingMeasures() {
        let measured = MeasuredURLs()
        let service = makeService { url in measured.add(url); return .raster(width: 1_000, height: 400) }
        service.store.recordIconSizes([
            URL(string: "https://guide.example/crisp.png")!: .raster(width: 1_418, height: 1_536),
            URL(string: "https://guide.example/soft.png")!: .raster(width: 150, height: 50),
            URL(string: "https://guide.example/broken.png")!: nil
        ])
        let crisp = channel("a", "CA EN: ALPHA", guide: "https://guide.example/crisp.png")
        XCTAssertEqual(service.displayedLogoURL(for: crisp)?.absoluteString, "https://guide.example/crisp.png")
        XCTAssertNil(service.displayedLogoURL(for: channel("b", "CA EN: BETA", guide: "https://guide.example/soft.png")))
        XCTAssertNil(service.displayedLogoURL(for: channel("c", "CA EN: GAMMA", guide: "https://guide.example/broken.png")))
        XCTAssertNil(service.displayedLogoURL(for: channel("d", "CA EN: DELTA", guide: "https://guide.example/never.png")))
        service.rejectGuideIcons([URL(string: "https://guide.example/crisp.png")!])
        XCTAssertNil(service.displayedLogoURL(for: crisp), "a placeholder is never drawn")
        XCTAssertTrue(measured.urls.isEmpty, "nothing was measured")
    }

    /// A guide icon sharp in the guide row (328 x 104 px) is drawn though it is smaller than the channel panel's box: the channel shows
    /// its guide's logo rather than its name. One below the row's size is not.
    func testAGuideIconSharpInTheRowIsDrawnThoughSmallerThanThePanel() {
        let service = makeService { _ in nil }
        service.store.recordIconSizes([
            URL(string: "https://guide.example/row-wide.png")!: .raster(width: 366, height: 125),
            URL(string: "https://guide.example/row-tall.png")!: .raster(width: 300, height: 226),
            URL(string: "https://guide.example/under.png")!: .raster(width: 220, height: 73)
        ])
        for (id, name) in [("w", "row-wide"), ("t", "row-tall")] {
            XCTAssertEqual(service.displayedLogoURL(for: channel(id, "CA EN: \(name)", guide: "https://guide.example/\(name).png"))?.lastPathComponent, "\(name).png")
        }
        XCTAssertNil(service.displayedLogoURL(for: channel("u", "CA EN: UNDER", guide: "https://guide.example/under.png")))
    }

    func testACrispGuideIconIsDrawnAndASoftOrUnmeasurableOneIsNot() async throws {
        let crisp = channel("a", "CA EN: ALPHA", guide: "https://guide.example/crisp.png")
        let vector = channel("v", "CA EN: VECTOR", guide: "https://guide.example/v.svg")
        let soft = channel("b", "CA EN: BETA", guide: "https://guide.example/soft.png")
        let broken = channel("c", "CA EN: GAMMA", guide: "https://guide.example/broken.png")
        let model = try await resolvedModel([crisp, vector, soft, broken]) { url in
            switch url.lastPathComponent {
            case "crisp.png": .raster(width: 1_000, height: 400)
            case "v.svg": .vector
            case "soft.png": .raster(width: 150, height: 50)
            default: nil
            }
        }
        XCTAssertEqual(model.effectiveLogoURL(for: crisp)?.absoluteString, "https://guide.example/crisp.png")
        XCTAssertEqual(model.effectiveLogoURL(for: vector)?.absoluteString, "https://guide.example/v.svg")
        XCTAssertNil(model.effectiveLogoURL(for: soft))
        XCTAssertNil(model.effectiveLogoURL(for: broken))
    }

    func testAGuideIconIsNotDrawnBeforeItIsMeasured() {
        let model = LiveTVModel(channels: lineup(), logoService: makeService { _ in .vector })
        XCTAssertNil(model.effectiveLogoURL(for: lineup()[8]))
    }

    func testARealGuideIconSharedByRegionalVariantsOfOneBrandIsKept() async throws {
        let model = try await resolvedModel(lineup())
        XCTAssertEqual(model.effectiveLogoURL(for: lineup()[5])?.absoluteString, "https://cdn.example/cbc.png")
        XCTAssertEqual(LiveTVLogoPlaceholders.brandKey("CA EN: CBC CALGARY HD"), LiveTVLogoPlaceholders.brandKey("CA EN: CBC EDMONTON HD"))
    }

    func testAGuideIconSharedByCountryEditionsOfOneChannelIsKept() async throws {
        let logo = "https://cdn.example/heaven.png"
        let channels = [channel("a", "7th Heaven", guide: logo), channel("b", "7th Heaven DK", guide: logo), channel("c", "7th Heaven NO", guide: logo)]
        XCTAssertEqual(LiveTVLogoPlaceholders.brandKey("7th Heaven DK"), LiveTVLogoPlaceholders.brandKey("7th Heaven"))
        let model = try await resolvedModel(channels)
        XCTAssertEqual(model.effectiveLogoURL(for: channels[1])?.absoluteString, logo)
        XCTAssertNotEqual(LiveTVLogoPlaceholders.brandKey("TV NO"), LiveTVLogoPlaceholders.brandKey("TV"), "a two-word name keeps its last word")
    }

    func testTwoBrandsSharingAURLAreNotEnoughButThreeAre() {
        let two = [channel("a", "ALPHA", guide: "https://x/y.png"), channel("b", "BETA", guide: "https://x/y.png")]
        XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: two).isEmpty)
        XCTAssertEqual(LiveTVLogoPlaceholders.placeholders(in: two + [channel("c", "GAMMA", guide: "https://x/y.png")]).count, 1)
    }

    /// One brand's other spellings sharing its real logo are one family, not unrelated brands: the logo is kept.
    func testARealLogoSharedByOneBrandsOtherSpellingsIsKept() {
        let groups: [[String]] = [
            ["TV: DISNEY JUNIOR", "US: DISNEY JR WEST HD", "CA: DISNEY JUNIOR FRANCE", "UK: DISNEY JR"],
            ["AT&T: WILLOW SPORTS", "US: WILLOW CRICKET HD", "CA EN: WILLOW CRICKET CANADA HD"],
            ["AT&T: AMERICAN HEROES CHANNEL", "US: AMERICA HEROES HD", "CA: AHC"],
            ["CA: ICI MONTREAL", "CA FR: ICI TELE ESTRIE HD", "CA FR: ICI TELE MAURICIE HD", "CA FR: ICI VANCOUVER"],
            ["AT&T: FOX (WNYW)", "AT&T: FOX 10 LOCAL PHOENIX", "AT&T: FOX 13 LOCAL SEATTLE", "AT&T: FOX 2 LOCAL DETROIT"],
            ["TV: CARTOON NETWORK", "PRIME: CARTOON NETWORK", "AT&T: CARTOON NETWORK", "CA EN| CARTOON NETWORK HD"],
            ["AT&T: THE BOB ROSS CHANNEL", "TV: BOB ROSS CHANNEL"],
            ["AF: TRACE SAHEL", "MUSIC: TRACE SAHEL", "UGA: TRACE SAHEL"]
        ]
        for names in groups {
            let channels = names.enumerated().map { channel("c\($0.offset)", $0.element, guide: "https://x/shared.png") }
            XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: channels).isEmpty, names[0])
        }
    }

    /// Spellings of one brand do not hide a placeholder: three unrelated brands still make one, whatever else shares it.
    func testUnrelatedBrandsStillMakeAPlaceholderAmongOneBrandsSpellings() {
        let names = ["DISNEY JUNIOR", "DISNEY JR", "CNN", "ESPN"]
        let channels = names.enumerated().map { channel("c\($0.offset)", $0.element, guide: "https://x/flag.png") }
        XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: Array(channels.prefix(3))).isEmpty, "two families")
        XCTAssertEqual(LiveTVLogoPlaceholders.placeholders(in: channels).count, 1)
        for names in [["NEWS ALPHA", "NEWS BRAVO", "NEWS CHARLIE"], ["ABC", "ABCX", "XYZ"]] {
            let others = names.enumerated().map { channel("s\($0.offset)", $0.element, guide: "https://x/s.png") }
            XCTAssertEqual(LiveTVLogoPlaceholders.placeholders(in: others).count, 1, "generic words and three-letter stems relate nothing: \(names)")
        }
    }

    func testSourcesAreCountedSeparately() {
        let channels = [
            channel("a", "ALPHA", guide: "https://x/y.png", source: "one"),
            channel("b", "BETA", guide: "https://x/y.png", source: "two"),
            channel("c", "GAMMA", guide: "https://x/y.png", source: "three")
        ]
        XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: channels).isEmpty)
    }

    func testAFlagTheUserChoseIsKept() async throws {
        let service = makeService { _ in .vector }
        let station = lineup()[0]
        let mine = try XCTUnwrap(URL(string: flag))
        _ = service.chooseURL(mine.absoluteString, for: LiveTVChannelLogoKey(channel: station))
        let model = try await resolvedModel(lineup(), service: service)
        XCTAssertEqual(model.effectiveLogoURL(for: station), mine)
        XCTAssertNil(model.placeholderScreeningKey(for: station), "a chosen logo is never screened")
    }

    func testAUserChoiceBeatsACrispGuideIcon() async throws {
        let service = makeService { _ in .vector }
        let solo = channel("s", "CA EN: UNIQUE", guide: "https://guide.example/unique.png")
        let mine = try XCTUnwrap(URL(string: "https://mine.example/logo.png"))
        _ = service.chooseURL(mine.absoluteString, for: LiveTVChannelLogoKey(channel: solo))
        let model = try await resolvedModel([solo], service: service)
        XCTAssertEqual(model.effectiveLogoURL(for: solo), mine)
    }

    func testServiceNeverFallsBackToTheProviderLogo() {
        let service = makeService { _ in .vector }
        let item = channel("p", "CA EN: UNIQUE", provider: "https://cdn.example/provider.png")
        XCTAssertNil(service.displayedLogoURL(for: item))
    }

    func testFallbackNameIsTheCleanedChannelName() {
        XCTAssertEqual(LiveTVModel.fallbackLogoName(for: lineup()[5]), "CBC CALGARY")
    }

    func testSectionMarkerRowsDoNotCount() {
        let markers = (1...4).map { channel("m\($0)", "##### SPORTS \($0) #####", guide: "https://x/y.png") }
        XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: markers).isEmpty)
    }

    // MARK: R1 — Single-network affiliate recognition & call-sign transitive equivalence

    func testSingleNetworkAffiliatesCollapseAcrossCityFirstFusedDialLocalNewsAndDiacritics() {
        let groups: [[String]] = [
            // City-first affiliates + call-sign-first + fused dial + noise tokens
            ["US: METROVILLE, ST KXYZ FOX 12 LOCAL HD", "US: KXYZ FOX12 A3", "US: FOX NEWS VIRTUAL"],
            // Diacritic network with dial + local news
            ["US: UNIMÁS 33 LOCAL", "US: UNIMAS (KABC) CITY", "US: UNIMAS NEWS"],
            // Fused dial + call-sign transitive equivalence (order-independent)
            ["US: KQRS LOCAL", "US: KQRS NEWS", "US: CBS (KQRS) HARBOR"],
            ["US: CBS (KQRS) HARBOR", "US: KQRS TV", "US: KQRS"]
        ]
        for names in groups {
            let channels = names.enumerated().map { channel("r1-\($0.offset)", $0.element, guide: "https://x/aff.png") }
            XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: channels).isEmpty, "\(names)")
        }
    }

    func testAffiliateAndCallSignRulesStillRejectPlaceholdersAndConflicts() {
        let rejectedGroups: [[String]] = [
            // Mixed network affiliate + unrelated brands
            ["US: FOX 12 LOCAL", "US: KXYZ FOX (KXYZ)", "US: ALPHA", "US: BETA"],
            // Three distinct networks sharing one placeholder
            ["US: ABC NEWS", "US: NBC NEWS", "US: CBS NEWS"],
            // Non-news sub-brands do not collapse into the parent network
            ["US: FOX", "US: FOX SPORTS", "US: FOX MOVIES"],
            // Conflicting networks sharing one call sign stay separate
            ["US: ABC (WXYZ)", "US: CBS (WXYZ)", "US: WXYZ"],
            // Common K/W English words do not act as standalone call signs
            ["US: WILD FOX", "US: ALPHA", "US: BETA"]
        ]
        for names in rejectedGroups {
            let channels = names.enumerated().map { channel("r1n-\($0.offset)", $0.element, guide: "https://x/bad.png") }
            XCTAssertEqual(LiveTVLogoPlaceholders.placeholders(in: channels).count, 1, "\(names)")
        }
    }

    // MARK: R2 — Same-brand naming grammar

    func testSameBrandGrammarCollapsesLeadingCanalOwnerAttributionAndPrefixInitials() {
        let keptGroups: [[String]] = [
            // Leading "canal" drops when a non-generic brand follows
            ["CANAL ZORRO", "ZORRO", "THE CANAL ZORRO HD"],
            // "BY <BRAND>" / "PRESENTED BY <BRAND>" owner attribution
            ["MOVIES BY ZORRO", "PRESENTED BY ZORRO", "ZORRO TV"],
            // Brand-prefix + initials even across sub-brand words (and with order reversed)
            ["QX MOVIES", "QX MOVIE CHANNEL", "ALPHA", "QXM"],
            ["QXM", "QX MOVIES", "QX MOVIE CHANNEL"]
        ]
        for names in keptGroups {
            let channels = names.enumerated().map { channel("r2-\($0.offset)", $0.element, guide: "https://x/brand.png") }
            XCTAssertTrue(LiveTVLogoPlaceholders.placeholders(in: channels).isEmpty, "\(names)")
        }
    }

    func testSameBrandGrammarRejectsUnrelatedCanalByShortStemAndCollisions() {
        let rejectedGroups: [[String]] = [
            ["CANAL ALPHA", "CANAL BRAVO", "CANAL CHARLIE"],
            ["MOVIES BY ALPHA", "SHOWS BY BRAVO", "DRAMA BY CHARLIE"],
            ["ABC", "ABCX", "XYZ"],
            ["Q! TV", "A&Q", "ZORRO"],
            ["E!", "A&E", "BRAVO"]
        ]
        for names in rejectedGroups {
            let channels = names.enumerated().map { channel("r2n-\($0.offset)", $0.element, guide: "https://x/bad2.png") }
            XCTAssertEqual(LiveTVLogoPlaceholders.placeholders(in: channels).count, 1, "\(names)")
        }
    }

    private final class MeasuredURLs: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [URL] = []
        var urls: [URL] { lock.withLock { stored } }
        func add(_ url: URL) { lock.withLock { stored.append(url) } }
    }
}
