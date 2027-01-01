import Foundation
import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVTMDbLogoMatcherTests: XCTestCase {
    /// TMDB networks (id, name) from the daily export that share names with Canadian channels.
    private static let networks: [TMDbNetworkEntry] = [
        (23, "CBC Television"), (201, "CBC"), (2548, "CBC"),
        (110, "CTV"), (403, "CTV"), (2909, "CTV"), (9284, "CTV"),
        (673, "CTV News Channel"), (218, "Global TV"), (8834, "Global News"),
        (2, "ABC"), (6, "NBC"), (2462, "NBC"), (9603, "NBC"), (71, "The CW"), (8795, "tv"), (1567, "Prime")
    ].map { TMDbNetworkEntry(id: $0.0, name: $0.1) }

    /// Origin countries TMDB reported for those networks (`nil` when it has none).
    private static let originCountries: [Int: String?] = [
        23: "CA", 201: "JP", 2548: "EG", 110: "CA", 403: "TW", 2909: "BY", 9284: nil, 673: "CA", 218: "CA",
        8834: "CA", 2: "US", 6: "US", 2462: "JP", 9603: "NA", 71: "US", 8795: nil, 1567: "NZ"
    ]

    private let matcher = LiveTVTMDbLogoMatcher(networks: networks)

    private func match(_ name: String, groups: [String] = [], country: String? = nil) -> Int? {
        let query = LiveTVTMDbChannelQuery(name: name, groups: groups, country: country)
        return LiveTVTMDbLogoMatcher.select(
            from: matcher.candidates(for: query), originCountries: Self.originCountries,
            channelCountry: LiveTVTMDbLogoMatcher.country(for: query)
        )?.networkID
    }

    /// Canadian stations in several spellings, with their TMDB network IDs.
    func testCanadianStationsInSeveralSpellings() {
        let expected: [(String, Int?)] = [
            ("CA EN: CBC CALGARY HD", 23), ("CA: CBC CHARLOTTETOWN (HD)", 23), ("CA EN: CBC EDMONTON HD", 23),
            ("CA: CBC FREDERICTON (HD)", 23), ("CA EN: CBC HALIFAX HD", 23), ("CA EN: CBC MONTREALHD", 23),
            ("CA EN: CTV WINNEPEG (CKY WINNIPEG)", 110), ("CA EN: CTV CALARY NEWS", 110), ("CA EN: CTV CALGARY", 110),
            ("CA EN: CTV HALIFAX", 110), ("CA EN: CTV KITCHENER HD", 110), ("CA EN: CTV NEWS CHANNEL", 673),
            ("CA EN: GLOBAL CALAGRY SD", 218), ("CA EN: GLOBAL HALIFAX SD", 218), ("CA EN: GLOBAL MARITIMES HD", 218),
            ("CA EN: GLOBAL MONTREAL", 218), ("CA EN: GLOBAL NEWS BC HD", 8834), ("CA EN: GLOBAL NEWS CALGARY HD", 8834)
        ]
        XCTAssertEqual(expected.count, 18)
        for (name, id) in expected {
            XCTAssertEqual(match(name), id, name)
        }
    }

    func testNormalisationStripsPrefixDecorationsQualityMarksAndSuperscripts() {
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("CA EN: CBC CALGARY HD"), "CBC CALGARY")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("US| ABC FHD"), "ABC")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("##### ABC ᶠᴴᴰ ⁶⁰ᶠᵖˢ #####"), "ABC")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("CA: CBC CHARLOTTETOWN (HD)"), "CBC CHARLOTTETOWN")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.normalized("Fox & Friends+"), "foxandfriendsplus")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.normalized("Télé-Québec"), "telequebec")
    }

    func testBrandKeyDropsProviderPrefixesCallSignsAffiliateNumbersAndPlaces() {
        let cases: [(String, String)] = [
            ("US: NBC 10 (WJAR) RHODE ISLAND (S) ᴿᴬᵂ", "NBC"),
            ("US: FOX 9 (KMSP) MINNEAPOLIS FHD", "FOX"),
            ("US: CW 53 FHD [COLUMBUS]", "CW"),
            ("US: ABC 11 LOUISVILLE KY (WHAS) FHD", "ABC"),
            ("RK: PBS NATURE ᴿᴬᵂ", "PBS NATURE"),
            ("AT&T: STINGRAY GREATEST HITS ᶠᴴᴰ", "STINGRAY GREATEST HITS"),
            ("CA: CBC ST JOHN'S (HD)", "CBC"),
            ("CA EN: CBC MONTREALHD", "CBC"),
            ("CA: CTV2 LONDON HD(R)", "CTV2"),
            ("CA EN: GLOBAL NEWS NATIONAL HD", "GLOBAL NEWS"),
            ("CA EN: CTV Sudbury FHD", "CTV"),
            ("US: TELEMUNDO 42 (KGLA-DT) NEW ORLEANS ᶠᴴᴰ", "TELEMUNDO")
        ]
        for (name, expected) in cases {
            XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey(name), expected, name)
        }
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("Toronto"), "Toronto", "a name that is only a place stays")
    }

    func testEventListingsAreNotChannels() {
        XCTAssertTrue(LiveTVTMDbLogoMatcher.isEventListing("flowrestling: Lucha Open (Mat 11) (2026-11-21 08:00:00)"))
        XCTAssertTrue(LiveTVTMDbLogoMatcher.isEventListing("PPV EVENT 36"))
        XCTAssertFalse(LiveTVTMDbLogoMatcher.isEventListing("CA EN: CBC CALGARY HD"))
    }

    func testAlternateKeyStripsCityFeedWordsAndProviderTypos() {
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("CA EN: CTV WINNEPEG (CKY WINNIPEG)"), "CTV")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("CA EN: GLOBAL CALAGRY SD"), "GLOBAL")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("CA EN: GLOBAL NEWS BC HD"), "GLOBAL NEWS")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("Toronto"), "Toronto")
    }

    func testCandidateRulesAndConfidence() {
        let exact = matcher.candidates(for: .init(name: "US| NBC HD"))
        XCTAssertEqual(exact.first?.rule, .exactName)
        XCTAssertEqual(exact.first?.confidence, LiveTVTMDbLogoMatcher.exactConfidence)
        let alias = matcher.candidates(for: .init(name: "CA EN: CBC CALGARY HD"))
        XCTAssertEqual(alias.first?.networkID, 23)
        XCTAssertEqual(alias.first?.rule, .alias)
        let alternate = matcher.candidates(for: .init(name: "Global News Calgary"))
        XCTAssertEqual(alternate.first(where: { $0.networkID == 8834 })?.rule, .alias)
        XCTAssertTrue(matcher.candidates(for: .init(name: "No Such Channel")).isEmpty)
        XCTAssertTrue(matcher.candidates(for: .init(name: "###")).isEmpty)
    }

    func testAliasMapsCWToTheCW() {
        XCTAssertEqual(match("##### CW ᶠᴴᴰ ⁶⁰ᶠᵖˢ #####", groups: ["US|Entertainment"]), 71)
    }

    func testCountryComesFromGroupThenNamePrefixThenChannelCountry() {
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "ABC", groups: ["CA|News"])), "CA")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "US| ABC", groups: ["Sports"])), "US")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "ABC", groups: [], country: "ca")), "CA")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "ABC", country: "United States")), "US")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "CA EN: CBC", groups: ["US|x"])), "US")
        XCTAssertNil(LiveTVTMDbLogoMatcher.country(for: .init(name: "ABC")))
    }

    func testCountryFilterKeepsOnlyMatchingOrUnknownNetworks() {
        XCTAssertEqual(match("NBC", country: "US"), 6)
        XCTAssertEqual(match("NBC", country: "JP"), 2462)
        XCTAssertNil(match("NBC", country: "FR"), "no NBC network is French")
    }

    func testTiesAndBelowThresholdStayUnmatched() {
        // Without a country two NBC networks (US and JP) score identically.
        XCTAssertNil(match("NBC"))
        let query = LiveTVTMDbChannelQuery(name: "ABC")
        let candidate = matcher.candidates(for: query)[0]
        let weak = LiveTVTMDbCandidate(networkID: 1, networkName: "x", confidence: 0.4, rule: .alternateName)
        XCTAssertNil(LiveTVTMDbLogoMatcher.select(from: [weak], originCountries: [1: "CA"], channelCountry: "CA"))
        XCTAssertEqual(
            LiveTVTMDbLogoMatcher.select(from: [candidate], originCountries: [2: "US"], channelCountry: "US")?.networkID, 2
        )
    }

    func testUnknownCountryLosesToAKnownMatchAndCannotPassOnAnAlternateKey() {
        let known = LiveTVTMDbCandidate(networkID: 1, networkName: "A", confidence: 0.5, rule: .alternateName)
        let unknown = LiveTVTMDbCandidate(networkID: 2, networkName: "A", confidence: 0.5, rule: .alternateName)
        XCTAssertEqual(
            LiveTVTMDbLogoMatcher.select(
                from: [unknown, known], originCountries: [1: "CA", 2: nil], channelCountry: "CA"
            )?.networkID, 1
        )
        XCTAssertNil(LiveTVTMDbLogoMatcher.select(from: [unknown], originCountries: [2: nil], channelCountry: "CA"))
        let exactUnknown = LiveTVTMDbCandidate(networkID: 3, networkName: "A", confidence: 0.9, rule: .exactName)
        XCTAssertEqual(
            LiveTVTMDbLogoMatcher.select(from: [exactUnknown], originCountries: [3: nil], channelCountry: "CA")?.networkID, 3
        )
    }

    func testResultIsDeterministicRegardlessOfCandidateOrder() {
        let query = LiveTVTMDbChannelQuery(name: "CA EN: CTV CALGARY", groups: ["CA|Local"])
        let candidates = matcher.candidates(for: query)
        let forward = LiveTVTMDbLogoMatcher.select(from: candidates, originCountries: Self.originCountries, channelCountry: "CA")
        let reverse = LiveTVTMDbLogoMatcher.select(
            from: candidates.reversed(), originCountries: Self.originCountries, channelCountry: "CA"
        )
        XCTAssertEqual(forward, reverse)
        XCTAssertEqual(forward?.networkID, 110)
    }

    /// Regional feeds of a network resolve to the network, a national news channel to its own network, and a brand with no
    /// regional variants to itself. Some names are misspelled on purpose.
    func testRegionalFeedsResolveToTheirNetworkNotAnotherOne() {
        let adultSwim = TMDbNetworkEntry(id: 80, name: "Adult Swim")
        let regionalMatcher = LiveTVTMDbLogoMatcher(networks: Self.networks + [adultSwim])
        var countries = Self.originCountries
        countries[80] = "US"
        let rows: [(name: String, group: String, expected: Int)] = [
            ("CA| CTV CALGARY ᴴᴰ", "CA| CANADA", 110),
            ("CA| CTV ATLENTIC (ATV MONCTON)", "CA| CANADA", 110),
            ("CA| CTV KITCHENER HD", "CA| CANADA", 110),
            ("CA| CTV NEWS CHANNEL ᴴᴰ", "CA| CANADA", 673),
            ("CA| GLOBAL CALAGRY SD", "CA| CANADA", 218),
            ("CA| GLOBAL MONTREAL", "CA| CANADA", 218),
            ("CA| GLOBAL MARITIMES HD", "CA| CANADA", 218),
            ("CA| CBC CALGARY HD", "CA| CANADA", 23),
            ("CA| ADULT SWIM HD", "CA| CANADA", 80)
        ]
        for row in rows {
            let query = LiveTVTMDbChannelQuery(name: row.name, groups: [row.group])
            let chosen = LiveTVTMDbLogoMatcher.select(
                from: regionalMatcher.candidates(for: query), originCountries: countries,
                channelCountry: LiveTVTMDbLogoMatcher.country(for: query)
            )
            print("G4 \(row.name) -> network \(chosen?.networkID.description ?? "none") (\(chosen?.rule.rawValue ?? "-"))")
            XCTAssertEqual(chosen?.networkID, row.expected, row.name)
        }
    }

    func testSuperscriptIResolutionPrefixesAndAdFreeTagCleanup() {
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("US: L\u{1DA6}V\u{1DA6}N"), "LiViN")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("NOW: HARBOR SPORT \u{1D41}\u{1D34}\u{1D30} \u{00B3}\u{2078}\u{2074}\u{2070}\u{1D3E}"), "HARBOR SPORT")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("US: HARBOR 2160P"), "HARBOR")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("TUBI: MAPLE NETWORK HD"), "MAPLE NETWORK")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("AT&T: TRVL (AD FREE) \u{1D3F}\u{1D2C}\u{1D42}"), "TRVL")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("AT&T: TRVL (AD-FREE) UHD"), "TRVL")
    }

    func testUKTVAliasesAndGBScopedHistoryAlias() {
        let ukNetworks: [TMDbNetworkEntry] = [
            (1001, "U&W"), (1002, "U&Drama"), (1003, "U&Alibi"), (1004, "U&Gold"), (1005, "U&Eden"),
            (1006, "Sky History"), (1007, "History")
        ].map { TMDbNetworkEntry(id: $0.0, name: $0.1) }
        let ukOrigins: [Int: String?] = [
            1001: "GB", 1002: "GB", 1003: "GB", 1004: "GB", 1005: "GB", 1006: "GB", 1007: "US"
        ]
        let ukMatcher = LiveTVTMDbLogoMatcher(networks: ukNetworks)
        func pick(_ name: String) -> Int? {
            let query = LiveTVTMDbChannelQuery(name: name)
            return LiveTVTMDbLogoMatcher.select(
                from: ukMatcher.candidates(for: query), originCountries: ukOrigins,
                channelCountry: LiveTVTMDbLogoMatcher.country(for: query)
            )?.networkID
        }
        XCTAssertEqual(pick("UK: WATCH HD"), 1001)
        XCTAssertEqual(pick("UK: DRAMA"), 1002)
        XCTAssertEqual(pick("UK: ALIBI +1"), 1003)
        XCTAssertEqual(pick("UK: GOLD"), 1004)
        XCTAssertEqual(pick("UK: EDEN"), 1005)
        XCTAssertEqual(pick("UK: HISTORY HD"), 1006)
        XCTAssertNil(pick("UK: HISTORY 2 HD"), "countryAliases must not expand into numbered family bases")
        XCTAssertNil(pick("UK: HISTORY 2 HEVC 4K"), "countryAliases must not expand into numbered family bases")
        XCTAssertEqual(pick("US: HISTORY HD"), 1007)
        XCTAssertNil(pick("US: DRAMA"))

        // If a domestic GB "History" exact network exists, exact match beats the GB Sky History alias.
        var withDomesticHistory = ukOrigins
        withDomesticHistory[1008] = "GB"
        let withDomesticMatcher = LiveTVTMDbLogoMatcher(networks: ukNetworks + [TMDbNetworkEntry(id: 1008, name: "History")])
        let gbQuery = LiveTVTMDbChannelQuery(name: "UK: HISTORY")
        XCTAssertEqual(
            LiveTVTMDbLogoMatcher.select(
                from: withDomesticMatcher.candidates(for: gbQuery), originCountries: withDomesticHistory, channelCountry: "GB"
            )?.networkID,
            1008
        )
    }

    func testUniqueForeignExactFallbackIsStrictAndRespectsTraps() {
        let foreignNetworks: [TMDbNetworkEntry] = [
            (2001, "Boreal 24"), (2002, "TVBR"), (2003, "Kite+"), (2004, "CNN"),
            (2005, "Horizon TV"), (2006, "Horizon TV"), (2007, "QTV"), (2008, "Drama"),
            (2009, "Maple Yes TV"), (2010, "TV One"), (2011, "True Crime Network")
        ].map { TMDbNetworkEntry(id: $0.0, name: $0.1) }
        let foreignOrigins: [Int: String?] = [
            2001: "FR", 2002: "TW", 2003: "US", 2004: "US",
            2005: "GB", 2006: "HK", 2007: "PK", 2008: "GB",
            2009: "CA", 2010: "US", 2011: "US"
        ]
        let foreignMatcher = LiveTVTMDbLogoMatcher(networks: foreignNetworks)
        func pick(_ name: String, country: String? = nil) -> Int? {
            let query = LiveTVTMDbChannelQuery(name: name, country: country)
            return LiveTVTMDbLogoMatcher.select(
                from: foreignMatcher.candidates(for: query), originCountries: foreignOrigins,
                channelCountry: LiveTVTMDbLogoMatcher.country(for: query)
            )?.networkID
        }
        // Unique international exact names resolve when no domestic candidate exists.
        XCTAssertEqual(pick("US: BOREAL 24"), 2001)
        XCTAssertEqual(pick("GB: BOREAL 24"), 2001)
        XCTAssertEqual(pick("US: TVBR"), 2002)
        XCTAssertEqual(pick("GB: KITE+"), 2003)
        XCTAssertEqual(pick("GB: CNN"), 2004)
        // Traps that must remain unmatched.
        XCTAssertNil(pick("US: HORIZON TV"), "ambiguous multi-country exact name")
        XCTAssertNil(pick("US: QTV"), "short 3-letter non-CNN name")
        XCTAssertNil(pick("US: DRAMA"), "generic brand word")
        XCTAssertNil(pick("US: MAPLE YES TV"), "US lineup must not inherit CA domestic station")
        XCTAssertEqual(pick("CA: MAPLE YES TV"), 2009, "CA domestic match still works")
        XCTAssertNil(pick("US: ONE TV"), "reversed words must not match TV One")
        XCTAssertNil(pick("US: JUSTICE CENTRAL"), "must not match True Crime Network")
        // Trailing "central" is part of the channel brand, not a timezone feed to strip before collapsing.
        let quizNetworks = [
            TMDbNetworkEntry(id: 2101, name: "Quiz Network"),
            TMDbNetworkEntry(id: 2102, name: "Harbor Central")
        ]
        let quizOrigins: [Int: String?] = [2101: "US", 2102: "US"]
        let quizMatcher = LiveTVTMDbLogoMatcher(networks: quizNetworks)
        let quizCentral = LiveTVTMDbChannelQuery(name: "US: QUIZ CENTRAL")
        XCTAssertNil(
            LiveTVTMDbLogoMatcher.select(from: quizMatcher.candidates(for: quizCentral), originCountries: quizOrigins, channelCountry: "US"),
            "trailing central must not collapse onto Quiz Network"
        )
        let harborCentral = LiveTVTMDbChannelQuery(name: "US: HARBOR CENTRAL")
        XCTAssertEqual(
            LiveTVTMDbLogoMatcher.select(from: quizMatcher.candidates(for: harborCentral), originCountries: quizOrigins, channelCountry: "US")?.networkID,
            2102,
            "exact Central brand names still match"
        )
        // Non-exact rules must never cross countries via the fallback.
        let aliasOnly = LiveTVTMDbCandidate(networkID: 2001, networkName: "Boreal 24", confidence: 0.7, rule: .alias)
        XCTAssertNil(LiveTVTMDbLogoMatcher.select(from: [aliasOnly], originCountries: foreignOrigins, channelCountry: "US"))

        // When callers defer foreign-exact fallback (allowForeignExact: false), unique foreign exact matches wait.
        let borealQuery = LiveTVTMDbChannelQuery(name: "US: BOREAL 24")
        XCTAssertNil(
            LiveTVTMDbLogoMatcher.select(
                from: foreignMatcher.candidates(for: borealQuery),
                originCountries: foreignOrigins, channelCountry: "US", allowForeignExact: false
            ),
            "allowForeignExact: false must hold foreign exact matches back until domestic Wikidata runs"
        )
        XCTAssertEqual(
            LiveTVTMDbLogoMatcher.select(
                from: foreignMatcher.candidates(for: borealQuery),
                originCountries: foreignOrigins, channelCountry: "US", allowForeignExact: true
            )?.networkID,
            2001
        )

        // Generic collapsed brands such as "Now TV" (collapsed key "now") must never cross countries.
        let genericBrandNetworks = [
            TMDbNetworkEntry(id: 2201, name: "Now TV"),
            TMDbNetworkEntry(id: 2202, name: "Sports TV")
        ]
        let genericBrandOrigins: [Int: String?] = [2201: "HK", 2202: "DE"]
        let genericBrandMatcher = LiveTVTMDbLogoMatcher(networks: genericBrandNetworks)
        XCTAssertNil(
            LiveTVTMDbLogoMatcher.select(
                from: genericBrandMatcher.candidates(for: LiveTVTMDbChannelQuery(name: "AT&T: NOW TV")),
                originCountries: genericBrandOrigins, channelCountry: "US"
            ),
            "Now TV collapses to generic word 'now' and must not match a foreign namesake"
        )
        XCTAssertNil(
            LiveTVTMDbLogoMatcher.select(
                from: genericBrandMatcher.candidates(for: LiveTVTMDbChannelQuery(name: "US: SPORTS TV")),
                originCountries: genericBrandOrigins, channelCountry: "US"
            ),
            "Sports TV collapses to generic word 'sports' and must not match a foreign namesake"
        )
    }

    func testSingularPluralExactFallbackMatchesMultiWordNamesWithoutCrossingCountries() {
        let networks = [
            TMDbNetworkEntry(id: 3001, name: "Nordic Sport Main Event"),
            TMDbNetworkEntry(id: 3002, name: "Harbor New"),
            TMDbNetworkEntry(id: 3003, name: "Apex Bus"),
            TMDbNetworkEntry(id: 3004, name: "Crest Sport")
        ]
        let origins: [Int: String?] = [3001: "GB", 3002: "US", 3003: "US", 3004: "AU"]
        let matcher = LiveTVTMDbLogoMatcher(networks: networks)
        let mainEvents = LiveTVTMDbChannelQuery(name: "UK: NORDIC SPORT MAIN EVENTS UHD")
        let candidates = matcher.candidates(for: mainEvents)
        XCTAssertEqual(candidates.first?.rule, .alternateName, "singular fallback must use alternateName, never exactName")
        XCTAssertEqual(
            LiveTVTMDbLogoMatcher.select(from: candidates, originCountries: origins, channelCountry: "GB")?.networkID,
            3001
        )
        XCTAssertNil(
            LiveTVTMDbLogoMatcher.select(
                from: matcher.candidates(for: LiveTVTMDbChannelQuery(name: "US: HARBOR NEWS")),
                originCountries: origins, channelCountry: "US"
            ),
            "must never singularize 'news'"
        )
        XCTAssertNil(
            LiveTVTMDbLogoMatcher.select(
                from: matcher.candidates(for: LiveTVTMDbChannelQuery(name: "US: APEX BUSS")),
                originCountries: origins, channelCountry: "US"
            ),
            "must never singularize words ending in 'ss'"
        )
        XCTAssertNil(
            LiveTVTMDbLogoMatcher.select(
                from: matcher.candidates(for: LiveTVTMDbChannelQuery(name: "GB: CREST SPORTS")),
                originCountries: origins, channelCountry: "GB"
            ),
            "singular fallback must never cross countries via uniqueForeignExact"
        )
    }

    func testDistributorCarrierPrefixesStripBeforeMatchingWithoutBreakingPrimeVideo() {
        let networks = [
            TMDbNetworkEntry(id: 3101, name: "Harbor Sports Network"),
            TMDbNetworkEntry(id: 3102, name: "Prime Video")
        ]
        let origins: [Int: String?] = [3101: "US", 3102: "US"]
        let matcher = LiveTVTMDbLogoMatcher(networks: networks)
        func pick(_ name: String) -> Int? {
            let query = LiveTVTMDbChannelQuery(name: name)
            return LiveTVTMDbLogoMatcher.select(
                from: matcher.candidates(for: query), originCountries: origins,
                channelCountry: LiveTVTMDbLogoMatcher.country(for: query)
            )?.networkID
        }
        XCTAssertEqual(pick("US: SLING HARBOR SPORTS NETWORK HD"), 3101)
        XCTAssertEqual(pick("US: PRIME HARBOR SPORTS NETWORK RAW"), 3101)
        XCTAssertEqual(pick("US: PRIME CA HARBOR SPORTS NETWORK HD"), 3101)
        XCTAssertEqual(pick("US: PRIME VIDEO"), 3102, "real brand starting with Prime must match directly")
        XCTAssertEqual(pick("US: PRIME VIDEO SERIES 1"), 3102, "family match on Prime Video must not strip Prime")
    }
}
