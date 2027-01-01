import CoreModels
import Foundation
import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

/// Tag derivation on rows in the formats playlists use, through the model so that the
/// name's prefix has filled country and language as it does in the app.
@MainActor
final class LiveTVChannelTaggingTests: XCTestCase {
    private func tags(_ name: String, groups: [String] = [], measured: LiveChannelResolutionLabel? = nil) -> Set<String> {
        let model = LiveTVModel(channels: [channel("a", name, groups: groups)])
        let named = model.channel(id: "a")!
        return Set(LiveTVChannelTagIndex.storedTagIDs(of: named, measured: measured))
    }

    func testParallelIndexMatchesSerialIndex() {
        let fixtures = LiveTVModel(channels: [
            channel("ca", "CA EN: CBC HALIFAX HD", groups: ["CA| ENTERTAINMENT EN"]),
            channel("fr", "FR: FRANCE 3 BRETAGNE", groups: ["FR| GENERAL"]),
            channel("sport", "CA FR: RDS UHD", groups: ["CA| SPORTS TV FR"]),
            channel("loop", "24/7 FRIENDS", groups: ["24/7 TV SHOWS"]),
            channel("radio", "BBC RADIO 1", groups: ["UK| RADIO"]),
            channel("news", "US: CNN", groups: ["US| NEWS"])
        ]).channels + [channel("marker", "##### SPORTS #####", groups: ["CA| SPORTS"])]
        let channels = (0..<20_000).map { fixtures[$0 % fixtures.count] }
        let serial = LiveTVChannelTagIndex.build(channels: channels)
        let parallel = LiveTVChannelTagIndex.buildInParallel(channels: channels)
        XCTAssertEqual(parallel.channelCount, channels.count)
        XCTAssertEqual(parallel.postings, serial.postings)
        XCTAssertTrue(parallel.postings.values.allSatisfy { $0 == $0.sorted() })
        XCTAssertTrue(LiveTVChannelTagIndex.buildInParallel(channels: []).postings.isEmpty)
        XCTAssertEqual(
            LiveTVChannelTagIndex.buildInParallel(channels: fixtures).postings,
            LiveTVChannelTagIndex.build(channels: fixtures).postings)
    }

    func testCanadianEnglishChannelGetsCountryLanguageAndNetwork() {
        let result = tags("CA EN: CTV HD", groups: ["CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ"])
        XCTAssertTrue(result.isSuperset(of: ["canada", "english", "ctv"]), "\(result)")
        XCTAssertFalse(result.contains("4k"))
        XCTAssertTrue(tags("CA EN: CTV2 BARRIE HD", groups: ["CA| ENTERTAINMENT EN"]).isSuperset(of: ["canada", "ctv", "region-barrie"]))
        XCTAssertTrue(tags("CA FR: TSN/RDS EXTRA 7", groups: ["CA| SPORTS TV FR"]).isSuperset(of: ["canada", "french", "tsn", "sports"]))
    }

    /// Regression: a list files CBC's Windsor station under `CA| NEWS TV EN` and names it `CBC WINDSOR NEWS`; it is a local
    /// station, not a news channel. The networks' news services and news feeds stay News.
    func testLocalNetworkStationInANewsGroupIsNotNews() {
        let windsor = tags("CA EN: CBC WINDSOR NEWS HD", groups: ["CA| NEWS TV EN"])
        XCTAssertFalse(windsor.contains("news"), "\(windsor)")
        XCTAssertTrue(windsor.isSuperset(of: ["canada", "english", "cbc"]), "\(windsor)")
        XCTAssertFalse(tags("CA EN: CTV TORONTO NEWS HD", groups: ["CA| NEWS TV EN"]).contains("news"))
        XCTAssertTrue(tags("CA EN: CTV NEWS CHANNEL HD", groups: ["CA| NEWS TV EN"]).contains("news"))
        XCTAssertTrue(tags("CA EN: CBC NEWS NETWORK HD", groups: ["CA| NEWS TV EN"]).contains("news"))
        XCTAssertTrue(tags("CA EN: BBC WORLD NEWS HD", groups: ["CA| NEWS TV EN"]).contains("news"))
        XCTAssertTrue(tags("CA EN: CP24", groups: ["CA| NEWS TV EN"]).contains("news"))
    }

    func testFrenchCanadianChannel() {
        let result = tags("CA FR: AHC", groups: ["CA| DOCUMENTARY TV FR"])
        XCTAssertTrue(result.isSuperset(of: ["canada", "french", "documentary"]), "\(result)")
    }

    /// Regression: single-code country prefixes (`FR:`, `DE:`, `ES:`, `IT:`, `US:`, `UK:`) and group-only country/language
    /// labels (`FR| GENERAL`, `BE| FRENCH`, `CH| FRENCH`, `US| SPANISH`) must produce Language tags — not only `CA FR:` rows.
    func testSingleCountryPrefixesAndGroupLabelsDeriveLanguagesWithoutFalsePositives() {
        // France (single prefix and group-only)
        XCTAssertTrue(tags("FR: TF1 HD", groups: ["FR| GENERAL"]).isSuperset(of: ["france", "french", "entertainment"]))
        XCTAssertTrue(tags("TF1 HD", groups: ["FR| FRANCE HD"]).isSuperset(of: ["france", "french"]))
        XCTAssertTrue(tags("FR: CANAL+ UHD", groups: ["4K| ᵁᴴᴰ ²¹⁶⁰ᴾ"]).isSuperset(of: ["france", "french", "4k", "canalplus"]))

        // Other single-language countries
        XCTAssertTrue(tags("DE: ZDF HD", groups: ["DE| GENERAL"]).isSuperset(of: ["germany", "german"]))
        XCTAssertTrue(tags("ES: ANTENA 3", groups: ["ES| GENERAL"]).isSuperset(of: ["spain", "spanish"]))
        XCTAssertTrue(tags("MX: LAS ESTRELLAS", groups: ["MX| GENERAL"]).isSuperset(of: ["mexico", "spanish"]))
        XCTAssertTrue(tags("IT: RAI 1", groups: ["IT| GENERAL"]).isSuperset(of: ["italy", "italian"]))
        XCTAssertTrue(tags("PT: RTP 1", groups: ["PT| GENERAL"]).isSuperset(of: ["portugal", "portuguese"]))
        XCTAssertTrue(tags("BR: GLOBO", groups: ["BR| GENERAL"]).isSuperset(of: ["brazil", "portuguese"]))
        XCTAssertTrue(tags("NL: NPO 1", groups: ["NL| GENERAL"]).isSuperset(of: ["netherlands", "dutch"]))
        XCTAssertTrue(tags("PL: TVP 1", groups: ["PL| GENERAL"]).isSuperset(of: ["poland", "polish"]))
        XCTAssertTrue(tags("TR: TRT 1", groups: ["TR| GENERAL"]).isSuperset(of: ["turkey", "turkish"]))
        XCTAssertTrue(tags("GR: ERT 1", groups: ["GR| GENERAL"]).isSuperset(of: ["greece", "greek"]))
        XCTAssertTrue(tags("SE: SVT 1", groups: ["SE| GENERAL"]).isSuperset(of: ["sweden", "swedish"]))
        XCTAssertTrue(tags("US: CNN HD", groups: ["US| NEWS"]).isSuperset(of: ["united-states", "english", "news", "cnn"]))
        XCTAssertTrue(tags("UK: BBC ONE", groups: ["UK| ENTERTAINMENT"]).isSuperset(of: ["united-kingdom", "english", "bbc"]))

        // Multilingual countries rely on explicit prefix or group language tokens
        XCTAssertTrue(tags("TVA SPORTS", groups: ["CA| SPORTS TV FR"]).isSuperset(of: ["canada", "french", "sports"]))
        XCTAssertTrue(tags("NOOVO", groups: ["CA| QUEBEC"]).isSuperset(of: ["canada", "french"]))
        XCTAssertTrue(tags("LA UNE", groups: ["BE| FRENCH"]).isSuperset(of: ["belgium", "french"]))
        XCTAssertTrue(tags("RTS UN", groups: ["CH| FRENCH"]).isSuperset(of: ["switzerland", "french"]))
        XCTAssertTrue(tags("SRF 1", groups: ["CH| DE"]).isSuperset(of: ["switzerland", "german"]))
        XCTAssertTrue(tags("RSI LA 1", groups: ["CH| IT"]).isSuperset(of: ["switzerland", "italian"]))
        XCTAssertTrue(tags("ZEE TV", groups: ["ASIA| HINDI TV"]).contains("hindi"))

        // Unmarked Canadian rows default to English (unless a French-Canadian brand/marker matches)
        let unmarkedCanada = tags("CA: UNKNOWN CHANNEL", groups: ["CA| GENERAL"])
        XCTAssertTrue(unmarkedCanada.contains("canada"))
        XCTAssertFalse(unmarkedCanada.contains("french"))
        XCTAssertTrue(unmarkedCanada.contains("english"))

        let unmarkedBelgium = tags("BE: UNKNOWN CHANNEL", groups: ["BE| GENERAL"])
        XCTAssertTrue(unmarkedBelgium.contains("belgium"))
        XCTAssertFalse(unmarkedBelgium.contains("french"))
        XCTAssertFalse(unmarkedBelgium.contains("dutch"))

        // Explicit language overrides the country's default language (no English pollution on US Spanish!)
        let usSpanishGroup = tags("US: UNIVISION HD", groups: ["US| SPANISH"])
        XCTAssertTrue(usSpanishGroup.isSuperset(of: ["united-states", "spanish"]))
        XCTAssertFalse(usSpanishGroup.contains("english"))

        let usLatinoGroup = tags("TELEMUNDO", groups: ["US| LATINO"])
        XCTAssertTrue(usLatinoGroup.isSuperset(of: ["united-states", "spanish"]))
        XCTAssertFalse(usLatinoGroup.contains("english"))

        let usSpanishPrefix = tags("US ES: TELEMUNDO", groups: ["US| GENERAL"])
        XCTAssertTrue(usSpanishPrefix.isSuperset(of: ["united-states", "spanish"]))
        XCTAssertFalse(usSpanishPrefix.contains("english"))

        let frArabic = tags("FR AR: AL JAZEERA", groups: ["FR| NEWS"])
        XCTAssertTrue(frArabic.isSuperset(of: ["france", "arabic"]))
        XCTAssertFalse(frArabic.contains("french"))

        // Channel titles mentioning a language/country (like "French Open") must NOT falsely tag the channel as French
        let frenchOpen = tags("US: FRENCH OPEN TENNIS", groups: ["US| TENNIS"])
        XCTAssertTrue(frenchOpen.isSuperset(of: ["united-states", "english", "tennis"]))
        XCTAssertFalse(frenchOpen.contains("french"))
    }

    /// Regression: non-English provider group labels (e.g. `FR| ENFANTS`, `FR| JEUNESSE`, `FR| CINÉMA`,
    /// `FR| DÉCOUVERTE`, `DE| KINDER`, `ES| INFANTIL`) and accented guide categories must produce Genre tags.
    func testMultilingualGroupLabelsAndAccentedGuideCategoriesDeriveGenres() {
        XCTAssertTrue(tags("FR: GULLI HD", groups: ["FR| ENFANTS"]).isSuperset(of: ["france", "french", "kids"]))
        XCTAssertTrue(tags("FR: TIJI", groups: ["FR| JEUNESSE"]).isSuperset(of: ["france", "french", "kids"]))
        XCTAssertTrue(tags("FR: DISNEY CHANNEL", groups: ["FR| DISNEY+"]).isSuperset(of: ["france", "french", "kids", "family"]))
        XCTAssertTrue(tags("FR: MANGAS", groups: ["FR| DESSINS ANIMÉS"]).isSuperset(of: ["france", "french", "kids"]))
        XCTAssertTrue(tags("FR: FRANCEINFO", groups: ["FR| INFO"]).isSuperset(of: ["france", "french", "news"]))
        XCTAssertTrue(tags("FR: CANAL+ CINEMA", groups: ["FR| CINÉMA"]).isSuperset(of: ["france", "french", "movies", "canalplus"]))
        XCTAssertTrue(tags("FR: PLANETE+", groups: ["FR| DÉCOUVERTE"]).isSuperset(of: ["france", "french", "documentary"]))
        XCTAssertTrue(tags("FR: TF1", groups: ["FR| GÉNÉRALISTE"]).isSuperset(of: ["france", "french", "entertainment"]))
        XCTAssertTrue(tags("FR: TRACE", groups: ["FR| MUSIQUE"]).isSuperset(of: ["france", "french", "music"]))
        XCTAssertTrue(tags("DE: KIKA", groups: ["DE| KINDER"]).isSuperset(of: ["germany", "german", "kids"]))
        XCTAssertTrue(tags("ES: CLAN", groups: ["ES| INFANTIL"]).isSuperset(of: ["spain", "spanish", "kids"]))
        XCTAssertTrue(tags("IT: BOING", groups: ["IT| BAMBINI"]).isSuperset(of: ["italy", "italian", "kids"]))

        // Accented French guide categories also map to Genre tags
        XCTAssertEqual(LiveTVChannelTagging.genreIDs(forGuideCategory: "Jeunesse"), ["kids"])
        XCTAssertEqual(LiveTVChannelTagging.genreIDs(forGuideCategory: "Cinéma"), ["movies"])
        XCTAssertEqual(LiveTVChannelTagging.genreIDs(forGuideCategory: "Actualités"), ["news"])
        XCTAssertEqual(LiveTVChannelTagging.genreIDs(forGuideCategory: "Documentaire"), ["documentary"])
    }

    /// Regression: US/Canadian place names (`Jackson`, `Washington`) must NEVER tag French or other non-US/CA
    /// channels, so picking France in the tag picker never shows US cities under Region.
    func testNonNorthAmericanChannelsNeverGetUSOrCanadianRegionTags() {
        let michaelJackson = tags("FR: MICHAEL JACKSON HD", groups: ["FR| MUSIQUE"])
        XCTAssertTrue(michaelJackson.isSuperset(of: ["france", "french", "music"]))
        XCTAssertFalse(michaelJackson.contains("region-jackson"), "\(michaelJackson)")

        let washington = tags("FR: DENZEL WASHINGTON", groups: ["FR| CINÉMA"])
        XCTAssertTrue(washington.isSuperset(of: ["france", "french", "movies"]))
        XCTAssertFalse(washington.contains("region-washington"), "\(washington)")

        let ukManchester = tags("UK: BBC MANCHESTER", groups: ["UK| GENERAL"])
        XCTAssertTrue(ukManchester.isSuperset(of: ["united-kingdom", "english"]))
        XCTAssertFalse(ukManchester.contains("region-manchester"), "\(ukManchester)")

        // US and Canadian channels still receive their regional market tags
        XCTAssertTrue(tags("CA EN: CBC HALIFAX HD", groups: ["CA| ENTERTAINMENT EN"]).contains("region-halifax"))
        XCTAssertTrue(tags("US: NBC WASHINGTON HD", groups: ["US| LOCAL"]).contains("region-washington"))
    }

    /// Regression: `France · French · Kids or Family` must match France's kids channels (both from French group
    /// labels like `FR| ENFANTS` / `FR| JEUNESSE` and kids brands inside generic groups like `FR| FRANCE HD`),
    /// never returning `0 channels`.
    func testFranceFrenchKidsAndFamilyFilterMatchesFrenchKidsChannels() {
        let model = LiveTVModel(channels: [
            channel("fr-gulli", "FR: GULLI HD", groups: ["FR| ENFANTS"]),
            channel("fr-tiji", "FR: TIJI", groups: ["FR| JEUNESSE"]),
            channel("fr-disney", "FR: DISNEY CHANNEL", groups: ["FR| FRANCE HD"]),
            channel("fr-canalj", "FR: CANAL J", groups: ["FR| CANAL+"]),
            channel("fr-piwi", "FR: PIWI+", groups: ["FR| GENERAL"]),
            channel("fr-teletoon", "FR: TELETOON+", groups: ["FR| GENERAL"]),
            channel("fr-tf1", "FR: TF1 HD", groups: ["FR| GÉNÉRALISTE"]),
            channel("ca-yoopa", "CA FR: YOOPA HD", groups: ["CA| KIDS TV FR"]),
            channel("us-cnn", "US: CNN HD", groups: ["US| NEWS"])
        ])

        XCTAssertEqual(model.matchingChannelCount(tagIDs: ["france", "french", "kids", "family"]), 6)
        XCTAssertEqual(model.matchingChannelCount(tagIDs: ["french", "kids"]), 7)
        XCTAssertEqual(model.matchingChannelCount(tagIDs: ["france", "french"]), 7)
    }

    /// Regression: selecting `France` and `French` in the tag picker must narrow `Network`, `Region`, `Country & Region`,
    /// `Sport`, and `Genre` to tags that actually have matching channels — never offering `BBC`, `ITV`, `CBC`, `CTV`,
    /// `TSN`, `Sportsnet`, `Jackson`, or `Washington` under France.
    func testPickerNarrowsNetworksRegionsCountriesAndGenresToSelectedTags() {
        let model = LiveTVModel(channels: [
            channel("fr-tf1", "FR: TF1 HD", groups: ["FR| GÉNÉRALISTE"]),
            channel("fr-f2", "FR: FRANCE 2 HD", groups: ["FR| GÉNÉRALISTE"]),
            channel("fr-m6", "FR: M6 HD", groups: ["FR| DIVERTISSEMENT"]),
            channel("fr-arte", "FR: ARTE HD", groups: ["FR| DÉCOUVERTE"]),
            channel("fr-bfm", "FR: BFM TV", groups: ["FR| INFO"]),
            channel("fr-canal", "FR: CANAL+ HD", groups: ["FR| CINÉMA"]),
            channel("fr-gulli", "FR: GULLI HD", groups: ["FR| ENFANTS"]),
            channel("fr-mj", "FR: MICHAEL JACKSON", groups: ["FR| MUSIQUE"]),
            channel("ca-cbc", "CA EN: CBC HALIFAX HD", groups: ["CA| NEWS TV EN"]),
            channel("ca-tsn", "CA EN: TSN 1 HD", groups: ["CA| SPORTS TV EN"]),
            channel("ca-tva", "CA FR: TVA MONTREAL", groups: ["CA| ENTERTAINMENT FR"]),
            channel("uk-bbc", "UK: BBC ONE HD", groups: ["UK| ENTERTAINMENT"]),
            channel("uk-itv", "UK: ITV 1 HD", groups: ["UK| ENTERTAINMENT"]),
            channel("us-nbc", "US: NBC WASHINGTON HD", groups: ["US| NEWS"])
        ])

        func tagIDs(in section: LiveTVFilterTag.Section, selected: [String]) -> Set<String> {
            Set(model.filterTagSections(selectedTagIDs: selected)
                .first { $0.id == section.rawValue }?
                .tags.map(\.tag.id) ?? [])
        }

        // Selecting France narrows Network strictly to France's networks and drops US/CA regions completely
        let frNetworks = tagIDs(in: .network, selected: ["france"])
        XCTAssertTrue(frNetworks.isSuperset(of: ["tf1", "france-tv", "m6", "arte", "bfm", "canalplus"]), "\(frNetworks)")
        for nonFrench in ["bbc", "itv", "cbc", "tsn", "nbc"] {
            XCTAssertFalse(frNetworks.contains(nonFrench), "France filter must not offer \(nonFrench): \(frNetworks)")
        }
        XCTAssertEqual(tagIDs(in: .region, selected: ["france"]), [], "France must not show US/CA cities like Jackson or Washington")
        // Same-section OR widening: Country & Region still lets you add Canada/UK/US alongside France
        XCTAssertTrue(tagIDs(in: .countryRegion, selected: ["france"]).isSuperset(of: ["france", "canada", "united-kingdom", "united-states"]))

        // Selecting France + French narrows Country & Region to countries with French channels (France, Canada only)
        let frLangCountries = tagIDs(in: .countryRegion, selected: ["france", "french"])
        XCTAssertEqual(frLangCountries, ["france", "canada"])
        XCTAssertEqual(tagIDs(in: .network, selected: ["france", "french"]), frNetworks)

        // Selecting France + French + Kids narrows Genre/Network/Sport cleanly without hiding selected chips
        let kidsGenres = tagIDs(in: .genre, selected: ["france", "french", "kids"])
        XCTAssertTrue(kidsGenres.contains("kids"))
        XCTAssertEqual(tagIDs(in: .sport, selected: ["france", "french", "kids"]), [])
        XCTAssertEqual(tagIDs(in: .network, selected: ["france", "french", "kids"]), [])
    }

    /// Regression: French regional editions (France 3 regions, BFM local, Outre-Mer La 1ère) derive French region tags
    /// and appear in the picker under France without leaking US/CA regions or false-matching national brands (`Paris Première`).
    func testFrenchRegionalFeedsGetFrenchRegionTagsAndStayScopedToFrance() {
        let cases: [(String, String, String?)] = [
            ("GOLD: FRANCE 3 BRETAGNE", "FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ", "Bretagne"),
            ("GOLD: FRANCE 3 PARIS IDF", "FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ", "Paris Île-de-France"),
            ("GOLD: FRANCE 3 COTE D-AZUR", "FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ", "Côte d'Azur"),
            ("GOLD: FRANCE 3 BNORMANDIE", "FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ", "Basse-Normandie"),
            ("FR: BFM Lyon FHD", "FR| GÉNÉRAL FHD", "Lyon"),
            ("FR: BFM Paris FHD", "FR| FRANCE HEVC FHD", "Paris Île-de-France"),
            ("GOLD: BFM NICE COTE D'AZUR ᴿᴬᵂ", "FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ", "Côte d'Azur"),
            ("GOLD: BFM GRAND LILLE ᴴᴰ", "FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ", "Lille"),
            ("FR: GUADELOUPE 1ERE HD", "FR| CARIBBEAN FHD", "Guadeloupe"),
            ("FR: MARTINIQUE 1ERE", "FR| CARIBBEAN FHD", "Martinique"),
            ("FR: PARIS PREMIERE HD", "FR| GÉNÉRAL FHD", nil),
            ("FR: MICHAEL JACKSON", "FR| MUSIQUE", nil),
            ("FR: WASHINGTON POST TV", "FR| INFO", nil)
        ]
        for (name, group, expected) in cases {
            let ch = channel(name, name, groups: [group])
            XCTAssertEqual(LiveTVChannelRegion.region(for: ch), expected, name)
            let derived = tags(name, groups: [group])
            if let expected {
                XCTAssertTrue(derived.contains(LiveTVFilterTagCatalog.regionTagID(expected)), "\(name) -> \(derived)")
            } else {
                XCTAssertFalse(derived.contains(where: { $0.hasPrefix("region-") }), "\(name) must not get region: \(derived)")
            }
        }

        // Picker scoping: France shows French regions only, Canada shows Canadian regions only
        let model = LiveTVModel(channels: [
            channel("fr-bzh", "GOLD: FRANCE 3 BRETAGNE", groups: ["FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ"]),
            channel("fr-lyon", "FR: BFM Lyon FHD", groups: ["FR| GÉNÉRAL FHD"]),
            channel("ca-hfx", "CA EN: CBC HALIFAX HD", groups: ["CA| ENTERTAINMENT EN"]),
            channel("us-dc", "US: NBC WASHINGTON HD", groups: ["US| NEWS"])
        ])
        let frRegions = Set(model.filterTagSections(selectedTagIDs: ["france"]).first { $0.id == LiveTVFilterTag.Section.region.rawValue }?.tags.map(\.tag.title) ?? [])
        let caRegions = Set(model.filterTagSections(selectedTagIDs: ["canada"]).first { $0.id == LiveTVFilterTag.Section.region.rawValue }?.tags.map(\.tag.title) ?? [])
        XCTAssertEqual(frRegions, ["Bretagne", "Lyon"])
        XCTAssertEqual(caRegions, ["Halifax"])
    }

    /// Regression: French regional feeds (`France3.fr@<Region>`, `BFM<City>.fr@SD`) and Outre-Mer stations (`.gp`, `.mq`, `.gf`)
    /// resolve to their matching regional XMLTV station when present in the guide.
    func testFrenchRegionalAndOutreMerGuideStationsResolveByName() {
        let stations: [String: [String]] = [
            "France3.fr@SD": ["France 3"],
            "France3.fr@Bretagne": ["F3 BRETAGNE"],
            "France3.fr@Alsace": ["F3 ALSACE"],
            "France3.fr@CotedAzur": ["France 3 Côte d'Azur"],
            "France3.fr@ParisIledeFrance": ["France 3 Paris Île-de-France", "France 3 Paris IDF"],
            "BFMLyon.fr@SD": ["BFM Lyon"],
            "Guadeloupe1ere.gp@SD": ["Guadeloupe la 1ère", "Guadeloupe 1ere"],
            "Martinique1ere.mq@SD": ["Martinique la 1ère", "Martinique 1ere"]
        ]
        let index = LiveTVGuideStationIndex(guideChannels: stations)
        XCTAssertEqual(index.resolve(name: "GOLD: FRANCE 3 BRETAGNE", country: "FR"), "France3.fr@Bretagne")
        XCTAssertEqual(index.resolve(name: "GOLD: FRANCE 3 ALSACE", country: "FR"), "France3.fr@Alsace")
        XCTAssertEqual(index.resolve(name: "GOLD: FRANCE 3 COTE D-AZUR", country: "FR"), "France3.fr@CotedAzur")
        XCTAssertEqual(index.resolve(name: "GOLD: FRANCE 3 PARIS IDF", country: "FR"), "France3.fr@ParisIledeFrance")
        XCTAssertEqual(index.resolve(name: "FR: BFM Lyon FHD", country: "FR"), "BFMLyon.fr@SD")
        XCTAssertEqual(index.resolve(name: "FR: GUADELOUPE 1ERE HD", country: "FR"), "Guadeloupe1ere.gp@SD")
        XCTAssertEqual(index.resolve(name: "FR: MARTINIQUE 1ERE", country: "FR"), "Martinique1ere.mq@SD")
    }

    /// Round 1 Regression (Pillar A): colliding 2-letter group prefixes, diaspora `+6H USA` markers, US state prefixes inside
    /// `US| LATIN UNIVISION`, broken channel prefixes, and bilingual Canada language tagging.
    func testRound1CountryCollisionsDiasporaTimezonesAndCanadaBilingualTagging() {
        var classifier = LiveTVLineupClassifier()
        func placed(_ name: String, _ group: String) -> LiveTVLineupClassifier.Placement {
            classifier.placement(of: channel(name, name, groups: [group]))
        }
        XCTAssertEqual(placed("UA: 1PLUS1", "UK| UKRAINE FHD"), .country("UA"))
        XCTAssertEqual(placed("CN: CCTV 4", "CH| CHINA TV"), .country("CN"))
        XCTAssertEqual(placed("MT-VIP: ANGLI 24/7", "MA| MALTA FHD"), .country("MT"))
        XCTAssertEqual(placed("MY: ANIMAL PLANET", "MA| MALAYSIA TV"), .country("MY"))
        XCTAssertEqual(placed("TN: CTS AMERICA", "TN| TAIWAN FHD"), .country("TW"))
        XCTAssertEqual(placed("AFG: ARIANA TV HD", "AG| AFGHANISTAN FHD"), .country("AF"))
        XCTAssertEqual(placed("VN: BEN TRE", "VI| VIETNAM TV"), .country("VN"))
        XCTAssertEqual(placed("HT: CANAL BLEU", "CR| HAITI TV"), .country("HT"))
        XCTAssertEqual(placed("SUN: CARIBBEAN", "CR| CARIBBEAN SUN"), .region("region.caribbean"))
        XCTAssertEqual(placed("HR: ATG LIVE", "HR| HORSE RACING FHD"), .group("HR| HORSE RACING FHD"))
        XCTAssertEqual(placed("AF: A+ IVOIRE", "FR| CANAL+ AFRICA FHD"), .region("region.africa"))
        XCTAssertEqual(placed("AR: ALGERIA A3", "AR| ALGERIE +5H USA ↗"), .country("DZ"))
        XCTAssertEqual(placed("AR: DUBAI TV", "AR| EMIRATES +5H USA ↗"), .country("AE"))
        XCTAssertEqual(placed("AR: MBC 1", "AR| MBC +5H USA ↗"), .region("region.arabic"))
        XCTAssertEqual(placed("AR: SAUDI 1", "AR| SAUDI HD ● السعودية"), .country("SA"))
        XCTAssertEqual(placed("AR: PALESTINE", "AR| PALESTINE HD ● فلسطين"), .country("PS"))
        // Non-colliding legitimate groups stay untouched
        XCTAssertEqual(placed("CH: SRF 1", "CH| SWITZERLAND FHD"), .country("CH"))
        XCTAssertEqual(placed("DE: SKY SPORT AUSTRIA 1", "DE| SKY SPORT AUSTRIA FHD"), .country("DE"))

        // US state prefix (`CA: BAKERSFIELD`) inside `US| LATIN UNIVISION` stays United States + Spanish (never Canada!)
        let univision = tags("CA: FRESNO: UNIVISION 21 KFTV-DT ᴿᴬᵂ", groups: ["US| LATIN UNIVISION ᶠᴴᴰ ⁶⁰ᶠᵖˢ"])
        XCTAssertTrue(univision.contains("united-states"))
        XCTAssertTrue(univision.contains("spanish"))
        XCTAssertFalse(univision.contains("canada"))
        XCTAssertFalse(univision.contains("english"))

        // Bilingual Canada language tagging: French-Canadian brands -> French, English CA -> English
        XCTAssertTrue(tags("CA: TSN 2 ᶠᴴᴰ", groups: ["CA| TSN SPORT ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]).contains("english"))
        XCTAssertTrue(tags("PRIME: GLOBAL REGINA ᴿᴬᵂ", groups: ["CA| PRIME ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]).contains("english"))
        XCTAssertTrue(tags("CA: CBC TORONTO", groups: ["CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]).contains("english"))
        for frCA in ["CA: ICI RDI", "CA: TVA SPORTS", "CA: RDS 1", "CA: TELE QUEBEC", "CA: YOOPA", "CA: TELEMAGINO", "CA: FRISSON"] {
            let t = tags(frCA, groups: ["CA| CANADA ᶠᴴᴰ ⁶⁰ᶠᵖˢ"])
            XCTAssertTrue(t.contains("french"), "\(frCA) -> \(t)")
            XCTAssertFalse(t.contains("english"), "\(frCA) -> \(t)")
        }

        // Broken prefixes & superscript U+1DA6 (`ᶦ`) in IPTVChannelName.split
        XCTAssertEqual(IPTVChannelName.split("Uk:  ITV Channel Islands FHD ◉").name, "ITV Channel Islands")
        XCTAssertEqual(IPTVChannelName.split("UK : ITV QUIZ FHD").name, "ITV QUIZ")
        XCTAssertEqual(IPTVChannelName.split("UK:: NATIONAL GEOGRAPHIC 4K").name, "NATIONAL GEOGRAPHIC")
        XCTAssertEqual(IPTVChannelName.split("UK; Baby TV HEVC 4K").name, "Baby TV")
        XCTAssertEqual(IPTVChannelName.split("UK: UK: SKY MIX HEVC 4K").name, "SKY MIX")
        XCTAssertEqual(IPTVChannelName.foldingSuperscripts("ᶜ\u{1DA6}ᵗʸ"), "city")
    }

    /// Round 1 Regression (Pillar B): country-scoped regional parsing across GB, DE, AT, ES, NL, MX, BR, AU, PL
    /// with zero cross-country collisions and zero brand false positives.
    func testRound1Top10CountryScopedRegionalParsing() {
        let cases: [(String, String, String?)] = [
            // GB
            ("UK: BBC ONE YORKSHIRE ◉", "UK| GENERAL ᶠᴴᴰ", "Yorkshire"),
            ("Uk:  ITV Channel Islands FHD ◉", "UK| GENERAL ᶠᴴᴰ", "Channel Islands"),
            ("UK: ITV1 GRANADA +1 ◉", "UK| GENERAL ᶠᴴᴰ", "Granada"),
            ("UK: COMEDY CENTRAL HD", "UK| GENERAL ᶠᴴᴰ", nil),
            // DE
            ("DE: WDR FHD KÖLN", "DE| GERMANY", "Köln"),
            ("DE: MDR HD S-ANHALT", "DE| GERMANY", "Sachsen-Anhalt"),
            ("DE: SAT.1 HAMBURG / SCHLESWIG-HOLSTEIN", "DE| GERMANY", "Hamburg-Schleswig-Holstein"),
            ("DE: FC BAYERN TV", "DE| SPORT", nil),
            // AT
            ("AT: ORF 2 KÄRNTEN ᶠᴴᴰ", "AT| AUSTRIA", "Kärnten"),
            ("AT: ORF2St FHD", "AT| AUSTRIA", "Steiermark"),
            ("AT: RED BULL SALZBURG", "AT| SPORT", nil),
            // ES
            ("ES: TELEMADRID HD", "ES| TDT", "Madrid"),
            ("ES: TV3 CAT HD", "ES| TDT", "Cataluña"),
            ("ES: REAL MADRID TV HD", "ES| SPORT", nil),
            // NL
            ("NL: OMROEP BRABANT HD", "NL| ALGEMEEN", "Noord-Brabant"),
            ("NL: AT5 ᶠᴴᴰ", "NL| ALGEMEEN", "Amsterdam"),
            ("NL: WILD WEST TV", "NL| ALGEMEEN", nil),
            // MX
            ("VIP: CANAL 6 (AGUASCALIENTES)", "MX| MEXICO ᶠᴴᴰ ⱽᴵᴾ", "Aguascalientes"),
            ("MX: MULTIMEDIOS MONTERREY HD", "MX| MEXICO TV", "Monterrey"),
            ("MX: ACAPULCO SHORE", "MX| MEXICO TV", nil),
            // BR
            ("BR: RECORD(GO)", "BR| BRAZIL", "Goiás"),
            ("BR: GLOBO RBS PORTO ALGRE", "BR| BRAZIL", "Porto Alegre"),
            // AU
            ("AU: CHANNEL 7 (QLD) ᴿᴬᵂ", "AU| AUSTRALIA", "Queensland"),
            ("AU: 10 SHAKE PERTH", "AU| AUSTRALIA", "Perth"),
            // PL (including Polish Ł/ł folding)
            ("PL: TVP3 LODZ ᴴᴰ", "PL| REGIONALNE", "Łódź"),
            ("PL: TVP3 WROCLAW ᶠᴴᴰ (NA)", "PL| KANAŁY (NA) ᶠᴴᴰ", "Wrocław")
        ]
        for (name, group, expected) in cases {
            let ch = channel(name, name, groups: [group])
            XCTAssertEqual(LiveTVChannelRegion.region(for: ch), expected, "\(name) [\(group)]")
        }
    }

    /// Round 1 Regression (Pillar C): ended/idle/bare event placeholders, pipe-embedded timestamps, P1 false-positive fixes,
    /// French News/Sports, and international multilingual genres.
    func testRound1EventPlaceholdersFalsePositivesAndGenres() {
        let ref = Date(timeIntervalSince1970: 1_796_569_482) // 2026-12-06T15:04:42Z
        let ended = LiveTVEventSlotClassifier.classify(
            name: "ENDED | BJÖRKLÖVEN - LULEÅ HOCKEY | Sat 05 Dec 15:05 CET (NO) | NO: VGTV PPV 4",
            groups: ["NO| VGTV PPV"], reference: ref)
        XCTAssertEqual(ended?.isIdle, true)
        let endPrefix = LiveTVEventSlotClassifier.classify(
            name: "End | Atlético de Madrid - Real Madrid | FR: DISNEY+ PPV 2",
            groups: ["FR| DISNEY+ PPV ⱽᴵᴾ"], reference: ref)
        XCTAssertEqual(endPrefix?.isIdle, true)
        XCTAssertEqual(LiveTVEventSlotClassifier.classify(name: "AFL TV | No Scheduled Event", groups: ["AU| AFL EVENTS PPV"], reference: ref)?.isIdle, true)
        XCTAssertEqual(LiveTVEventSlotClassifier.classify(name: "Setanta | Event 12", groups: ["IE| SETANTA PPV"], reference: ref)?.isIdle, true)
        XCTAssertEqual(LiveTVEventSlotClassifier.classify(name: "NFL | 4K -", groups: ["US| NFL EVENTS PPV"], reference: ref)?.isIdle, true)
        XCTAssertEqual(LiveTVEventSlotClassifier.classify(name: "(MLS) 01 | TBD vs. TBD", groups: ["US| MLS PPV"], reference: ref)?.isIdle, true)
        let upcoming = LiveTVEventSlotClassifier.classify(
            name: "Next | AC Milan vs. Parme | Serie A | 2026-12-06 | 19:45 (GMT) | FR: DAZN PPV 97",
            groups: ["FR| DAZN EVENTS PPV"], reference: ref)
        XCTAssertEqual(upcoming?.isIdle, false)
        XCTAssertNotNil(upcoming?.start)

        // P1 false positives fixed
        let disneyPPV = tags("Next | Real Madrid vs Barcelona | FR: DISNEY+ PPV 1", groups: ["FR| DISNEY+ PPV ⱽᴵᴾ"])
        XCTAssertFalse(disneyPPV.contains("kids"))
        XCTAssertFalse(disneyPPV.contains("family"))
        let tntSport = tags("UK: TNT SPORT 1 HD", groups: ["UK| TNT SPORT HD"])
        XCTAssertTrue(tntSport.contains("sports"))
        XCTAssertFalse(tntSport.contains("entertainment"))
        let beinCinema = tags("FR: BEIN CINEMA 1", groups: ["FR| 24/7 BEIN CINEMA ᶠᴴᴰ"])
        XCTAssertTrue(beinCinema.contains("movies"))
        XCTAssertFalse(beinCinema.contains("bein-sports"))

        // P2 French News + Sports + Polish/Dutch multilingual genres
        XCTAssertTrue(tags("FR: BFM TV HD", groups: ["FR| GÉNÉRAL FHD"]).contains("news"))
        XCTAssertTrue(tags("FR: CNEWS HD", groups: ["FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ"]).contains("news"))
        XCTAssertTrue(tags("FR: LCI HD", groups: ["FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ"]).contains("news"))
        XCTAssertTrue(tags("FR: LIGUE1+ 2 ⱽᴵᴾ ᶠᴴᴰ", groups: ["FR| LIGUE1+ ᶠᴴᴰ ⱽᴵᴾ"]).isSuperset(of: ["sports", "football", "ligue1plus"]))
        XCTAssertTrue(tags("PL: TVP 1", groups: ["PL| OGÓLNOTEMATYCZNE ᶠᴴᴰ"]).contains("entertainment"))
        XCTAssertTrue(tags("PL: MINI MINI+", groups: ["PL| DLA DZIECI ᶠᴴᴰ"]).contains("kids"))
        XCTAssertTrue(tags("NL: RTL 4", groups: ["NL| TELE2 VERMAAK"]).contains("entertainment"))
    }

    /// Round 1 Regression (Pillar D): logo matcher country inference beyond 7 Anglophone codes, emoji/HEVC/timeshift cleanup,
    /// curated Wikidata QID resolution, and uncorrupted `STINGRAY CLASSICA`.
    func testRound1LogoMatcherGlobalCountryNormalizationAndCuratedQID() {
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "GOLD: FRANCE 3 BRETAGNE", groups: ["FR| FRANCE ᴳᴼᴸᴰ ᶠᴴᴰ"])), "FR")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "DE: WDR FHD KÖLN", groups: ["DE| GERMANY"])), "DE")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "UA: 1PLUS1", groups: ["UK| UKRAINE FHD"])), "UA")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("UK: BEIN SP⚽RTS 1 HEVC ◉"), "BEIN SPORTS 1")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("UK: ALIBI +1 ᶠᴴᴰ ◉"), "ALIBI")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.alternateKey("VIP: FRANCE 3 BRETAGNE HD"), "FRANCE 3")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.primaryKey("CA FR: STINGRAY CLASSICA"), "STINGRAY CLASSICA")
        XCTAssertEqual(
            LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "US: SPECTRUM NEWS 1 NY", groups: ["US| NEWS"]), country: "US"),
            "Q8045983"
        )
    }

    func testRound2FalsePositiveFixesShowLoopAndEventParsers() {
        // 1. ASIA| UK TV Indian channels must not default to English
        let asiaUK = tags("IN: AAJ TAK", groups: ["ASIA| UK TV"])
        XCTAssertFalse(asiaUK.contains("english"))
        // 2. US| TELEMUNDO NETWORK -> Spanish (not English)
        let telemundo = tags("US: TELEMUNDO 52", groups: ["US| TELEMUNDO NETWORK"])
        XCTAssertTrue(telemundo.contains("spanish"))
        XCTAssertFalse(telemundo.contains("english"))
        // 3. Super League Basketball must NOT be tagged Rugby
        let slb = tags("DAZN 01 | Super League Basketball: London Lions vs Cheshire", groups: ["UK| DAZN EVENTS PPV"])
        XCTAssertTrue(slb.contains("basketball"))
        XCTAssertFalse(slb.contains("rugby"))
        // 4. HR| HORSE RACING must NOT be tagged Croatia / Croatian, while keeping genuine US/UK prefixes
        let hr = tags("HR: DUBAI RACING", groups: ["HR| HORSE RACING FHD"])
        XCTAssertFalse(hr.contains("croatia"))
        XCTAssertFalse(hr.contains("croatian"))
        XCTAssertTrue(hr.contains("sports"))
        // 5. IT| LNP PASS Serie A2 / Golfo must NOT trigger Football or Golf
        let lnp = tags("LNP 01 | Serie A2: Solbat Golfo Piombino vs Pesaro", groups: ["IT| LNP PASS PPV"])
        XCTAssertTrue(lnp.contains("basketball"))
        XCTAssertFalse(lnp.contains("football"))
        XCTAssertFalse(lnp.contains("golf"))
        // 6. Finnish MTV & PPV sponsors must NOT trigger Music
        XCTAssertFalse(tags("FL: MTV URHEILU 1", groups: ["8K| SPORT ON AIR"]).contains("music"))
        XCTAssertFalse(tags("DAZN 05 | Allianz MTV Stuttgart", groups: ["DE| DAZN EVENTS PPV"]).contains("music"))
        // 7. Global Youth Sevens must NOT match Canadian Global network
        XCTAssertFalse(tags("STAN 01 | Global Youth Sevens 2026", groups: ["AU| STAN EVENTS PPV"]).contains("global"))
        // 8. US station call signs WRC / WSBK must NOT trigger Motorsport
        XCTAssertFalse(tags("US: NBC (WRC) WASHINGTON DC", groups: ["US| NBC"]).contains("motorsport"))
        XCTAssertFalse(tags("US: CBS (WSBK) BOSTON FHD", groups: ["US| CBS"]).contains("motorsport"))
        // 9. 24/7 ShowLoop titles & beIN Documentary/KDS must NOT trigger Sports
        let fb = tags("24/7: FRUIT BASKET", groups: ["US| 24/7 CARTOON"])
        XCTAssertTrue(fb.contains("24-7"))
        XCTAssertFalse(fb.contains("basketball"))
        XCTAssertFalse(fb.contains("sports"))
        XCTAssertFalse(tags("FR: BEIN DOCUMENTARY 1", groups: ["FR| 24/7 BEIN CINEMA"]).contains("bein-sports"))
        // 10. CA: MAX -> French
        XCTAssertTrue(tags("CA: MAX", groups: ["CA| CANADA"]).contains("french"))
        // FL: -> FI country alias
        XCTAssertEqual(LiveTVLineupPlace.countryPrefixAliases["FL"], "FI")
        // ShowLoop / FAST upgrades
        XCTAssertEqual(LiveTVChannelKind.classify(name: "US: TOM HANKS", groups: ["US| 24/7 MOVIES/ACTORS"]), .showLoop)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "TR: ADA MASALI 4K", groups: ["TR| DIZILER FHD"]), .showLoop)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "FR: ANGELO", groups: ["FR| LUXPLAY"]), .showLoop)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "FR: LUXPLAY ACTION", groups: ["FR| LUXPLAY"]), .fast)
        XCTAssertEqual(LiveTVChannelKind.classify(name: "UK: PRIME VIDEO SERIE 1", groups: ["UK| PRIME VIDEO SERIES"]), .fast)
        // Event parser fixes: 24h+PM, March Madness empty slot, - DD/MM HH:MM, // UK, start:ISO, | Ended, PSC Match N
        let ref = Date(timeIntervalSince1970: 1_796_570_000) // Dec 6 2026
        let max24h = LiveTVEventSlotClassifier.classify(name: "MAX 01 | Ligue 1 @ Sep 6 14:30 PM", groups: ["FR| MAX EVENTS PPV VIP"], reference: ref)
        XCTAssertNotNil(max24h?.start)
        let mmIdle = LiveTVEventSlotClassifier.classify(name: "March Madness 01:", groups: ["US| NCAA MARCH MADNESS VIP"], reference: ref)
        XCTAssertEqual(mmIdle?.isIdle, true)
        let flo = LiveTVEventSlotClassifier.classify(name: "2025 College Hockey - 22/10 19:00", groups: ["US| FLO SPORTS PPV"], reference: ref)
        XCTAssertNotNil(flo?.start)
        let endedPipe = LiveTVEventSlotClassifier.classify(name: "RFEF 01 | PRÓXIMO | Ended 06/12 15:00", groups: ["ES| RFEF PPV"], reference: ref)
        XCTAssertEqual(endedPipe?.isIdle, true)
        let psc = LiveTVEventSlotClassifier.classify(name: "PSF 23 | PSC Match 23", groups: ["UK| PSF EVENTS PPV"], reference: ref)
        XCTAssertEqual(psc?.isIdle, true)
    }

    func testEventTimesNamedByPlaceFollowItsSummerClock() {
        let summer = Date(timeIntervalSince1970: 1_784_073_600) // 2026-07-15 00:00 UTC
        let winter = Date(timeIntervalSince1970: 1_796_570_000) // 2026-12-06
        func start(_ name: String, _ reference: Date) -> String? {
            LiveTVEventSlotClassifier.classify(name: name, groups: ["CA| CFL PPV"], reference: reference)?.start?.formatted(.iso8601)
        }
        XCTAssertEqual(start("CFL 01: Lions vs Elks | Sat 18th Jul 6:30 PM ET", summer), "2026-07-18T22:30:00Z")
        XCTAssertEqual(start("CFL 01: Lions vs Elks | Sat 5th Dec 6:30 PM ET", winter), "2026-12-05T23:30:00Z")
        XCTAssertEqual(start("CFL 01: Lions vs Elks | 18-07-2026 | 18:30 (PT)", summer), "2026-07-19T01:30:00Z")
        XCTAssertEqual(start("League 4 | Barrow vs Wrexham // UK Sat 18 Jul 3:00pm // ET Sat 18 Jul 10:00am", summer), "2026-07-18T14:00:00Z")
        XCTAssertEqual(start("League 4 | Barrow vs Wrexham // ET Sat 18 Jul 10:00am", summer), "2026-07-18T14:00:00Z")
        XCTAssertEqual(start("League 4 | Barrow vs Wrexham // UK Sat 5 Dec 3:00pm", winter), "2026-12-05T15:00:00Z")
        // A name that states the season keeps the offset it states.
        XCTAssertEqual(start("CFL 01: Lions vs Elks | Sat 18th Jul 6:30 PM EDT", summer), "2026-07-18T22:30:00Z")
    }

    func testRound2GuideStationRoutingAndLogoPrecedence() {
        // Guide station index: @<Country> routing, UK London default priority, GB NEWS, SKY SPORTS PL, ARD WDR, AT->DE, AU state->capital, CanalPlus1.pl
        let index = LiveTVGuideStationIndex(guideChannels: [
            "Eurosport1.fr@UK": ["Eurosport 1 UK"],
            "Eurosport1.fr@France": ["Eurosport 1 France"],
            "BBCOne.uk@East": ["BBC One East"],
            "BBCOne.uk@London": ["BBC One London"],
            "ITV1.uk@Wales": ["ITV1 Wales"],
            "ITV1.uk@London": ["ITV1 London"],
            "GBNews.uk@SD": ["GB News"],
            "SkySportsPremierLeague.uk@HD": ["Sky Sports Premier League"],
            "WDRFernsehen.de@Koln": ["WDR Köln"],
            "ORFIII.at@HD": ["ORF III"],
            "9Gem.au@Sydney": ["9Gem Sydney"],
            "TVNoord.nl@SD": ["TV Noord"],
            "CanalPlus1.pl@SD": ["Canal+ 1"]
        ])
        XCTAssertEqual(index.resolve(name: "FR: EUROSPORT 1", country: "FR"), "Eurosport1.fr@France")
        XCTAssertEqual(index.resolve(name: "UK: BBC 1", country: "GB"), "BBCOne.uk@London")
        XCTAssertEqual(index.resolve(name: "UK: BBC ONE LONDON", country: "GB"), "BBCOne.uk@London")
        XCTAssertEqual(index.resolve(name: "UK: ITV 1", country: "GB"), "ITV1.uk@London")
        XCTAssertEqual(index.resolve(name: "UK: GB NEWS 4K", country: "GB"), "GBNews.uk@SD")
        XCTAssertEqual(index.resolve(name: "UK: SKY SPORTS PL", country: "GB"), "SkySportsPremierLeague.uk@HD")
        XCTAssertEqual(index.resolve(name: "DE: WDR FHD KÖLN", country: "DE"), "WDRFernsehen.de@Koln")
        XCTAssertEqual(index.resolve(name: "AT: ORF 3", country: "AT"), "ORFIII.at@HD")
        XCTAssertEqual(index.resolve(name: "AU: 9GEM NSW", country: "AU"), "9Gem.au@Sydney")
        XCTAssertEqual(index.resolve(name: "NL: RTV NOORD", country: "NL"), "TVNoord.nl@SD")
        XCTAssertFalse(LiveTVGuideStationIndex.isTimeShiftedStation("CanalPlus1.pl@SD"))
        XCTAssertFalse(LiveTVGuideStationIndex.isTimeShifted("UK: BBC ONE NORTH WEST"))

        // Logo matcher: exact vs descriptor curated QID split, CANAL+LIVE split, ASIA| UK TV country, THE FIRST 48 guard
        XCTAssertNil(LiveTVTMDbLogoMatcher.exactCuratedWikidataQID(for: .init(name: "UK: SKY SPORTS MAIN EVENT", groups: ["UK| SKY SPORTS"]), country: "GB"))
        XCTAssertEqual(LiveTVTMDbLogoMatcher.descriptorCuratedWikidataQID(for: .init(name: "UK: SKY SPORTS F1", groups: ["UK| SKY SPORTS"]), country: "GB"), "Q1340204")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.descriptorCuratedWikidataQID(for: .init(name: "FR: CANAL+LIVE 5", groups: ["FR| CANAL+"]), country: "FR"), "Q1032540")
        XCTAssertEqual(LiveTVTMDbLogoMatcher.country(for: .init(name: "IN: KTV", groups: ["ASIA| UK TV"])), "IN")
        let firstMatcher = LiveTVWikidataLogoMatcher(entries: [
            WikidataLogoEntry(qid: "Q100976339", label: "The First TV", altLabels: ["The First"], file: "The First TV logo.png")
        ])
        XCTAssertNil(firstMatcher.match(.init(name: "TV: THE FIRST 48", groups: ["US| CRIME"]), country: "US"))
    }

    func testRound3PolishTimezoneRegexPrimaryLabelAndTagGuards() {
        // 1. pipeWeekdayDateRegex 24-hour time MUST capture EST/CET timezone (not drop space before TZ)
        let ref = Date(timeIntervalSince1970: 1_796_586_300) // 2026-12-06 19:45:00 UTC
        let estEvent = LiveTVEventSlotClassifier.classify(
            name: "ESPN+ 01 | College Basketball | Sun 06 Dec 12:15 EST", groups: ["US| ESPN+ EVENTS PPV"], reference: ref
        )
        // 12:15 EST = 17:15 UTC (2.5h before 19:45 UTC -> still within 3h live window!)
        XCTAssertNotNil(estEvent?.start)
        if let start = estEvent?.start {
            XCTAssertEqual(Int(ref.timeIntervalSince(start)), 9_000, accuracy: 60)
        }
        // 2. PBS vs WHUT-TV primary-label tie-break (WHUT-TV has altLabel "PBS" & smaller QID string)
        let pbsMatcher = LiveTVWikidataLogoMatcher(entries: [
            WikidataLogoEntry(qid: "Q15995586", label: "WHUT-TV", altLabels: ["PBS", "WHUT"], file: "Whut washington.JPG"),
            WikidataLogoEntry(qid: "Q215616", label: "PBS", altLabels: ["Public Broadcasting Service"], file: "PBS logo 2019.svg")
        ])
        let pbsMatched = pbsMatcher.match(.init(name: "TV: EUGENE, OR KEPB PBS 28", groups: ["US| PBS"]), country: "US")
        XCTAssertEqual(pbsMatched?.qid, "Q215616")
        // 3. Single-word generic descriptor guard (`SUPER MARIO BROTHERS` must NOT match `SUPER CHANNEL`)
        XCTAssertNil(LiveTVTMDbLogoMatcher.curatedWikidataQID(for: .init(name: "RK: SUPER MARIO BROTHERS", groups: ["US| ROKU"]), country: "US"))
        // 4. FILMRISE FOOD is NOT Movies, FILMRISE MOVIES IS Movies; HOCKEYALLSVENSKAN -> Ice Hockey
        XCTAssertFalse(tags("US: FILMRISE FOOD", groups: ["US| ROKU"]).contains("movies"))
        XCTAssertTrue(tags("US: FILMRISE MOVIES", groups: ["US| ROKU"]).contains("movies"))
        XCTAssertTrue(tags("PLAY+ 01 | HockeyAllsvenskan: Djurgarden vs AIK (\(LiveTVEventStamp.upcoming().stamp))", groups: ["SE| PLAY+ PPV"]).contains("ice-hockey"))
        // 5. Name-level Spanish & South Asian overrides + FR| LUXPLAY 24/7 & genres + residual network guards
        let uni = tags("US: UNIVISION NOW", groups: ["US| PRIME"])
        XCTAssertTrue(uni.contains("spanish"))
        XCTAssertFalse(uni.contains("english"))
        XCTAssertTrue(tags("IN: PTC PUNJABI", groups: ["ASIA| UK TV"]).contains("punjabi"))
        let lux = tags("FR: LUXPLAY HORREUR 1", groups: ["FR| LUXPLAY ᶠᴴᴰ"])
        XCTAssertTrue(lux.isSuperset(of: ["24-7", "movies"]))
        XCTAssertFalse(tags("US: OCTOBER SKY ᴿᴬᵂ", groups: ["US| 24/7 PRIME VIDEO"]).contains("sky"))
        XCTAssertFalse(tags("IN: ITV GOLD", groups: ["ASIA| UK TV"]).contains("itv"))
        // 6. Guide index edge cases: @IrelandPlus1 -> IE, @Plus1Freeview shifted, US @Georgia stays US
        let guideIndex = LiveTVGuideStationIndex(guideChannels: [
            "Channel4.uk@IrelandPlus1": ["Channel 4 +1 Ireland"],
            "Channel4.uk@UKPlus1": ["Channel 4 +1"],
            "ITV3.uk@Plus1Freeview": ["ITV3 +1"],
            "ITV3.uk@HD": ["ITV3"]
        ])
        XCTAssertEqual(guideIndex.resolve(name: "UK: CHANNEL 4 +1", country: "GB"), "Channel4.uk@UKPlus1")
        XCTAssertEqual(guideIndex.resolve(name: "UK: ITV 3", country: "GB"), "ITV3.uk@HD")
    }

    func testProviderGroupGivesTheGenreOnce() {
        XCTAssertTrue(tags("CA EN: CBC EDMONTON HD", groups: ["CA| KIDS TV EN"]).isSuperset(of: ["kids", "cbc"]))
        XCTAssertTrue(tags("CA EN: CTV CALARY NEWS", groups: ["CA| NEWS TV EN"]).contains("news"))
        XCTAssertTrue(tags("CA EN: CBC CALGARY HD", groups: ["CA| ENTERTAINMENT EN"]).contains("entertainment"))
        XCTAssertTrue(tags("US EN: X", groups: ["US| 24/7 KIDS/FAMILY ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]).isSuperset(of: ["kids", "family", "24-7"]))
    }

    func testSportsGroupsGiveSportsAndTheSport() {
        let result = tags("CA EN: TSN 1 HD", groups: ["CA| TSN SPORT ᶠᴴᴰ ⁶⁰ᶠᵖˢ"])
        XCTAssertTrue(result.isSuperset(of: ["sports", "tsn"]), "\(result)")
        XCTAssertTrue(tags("US: NHL NETWORK", groups: ["US| SPORT ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]).isSuperset(of: ["sports", "ice-hockey"]))
        XCTAssertTrue(tags("US: SOMETHING | Arsenal vs Chelsea", groups: ["CA| SOCCER EVENTS PPV"]).isSuperset(of: ["sports", "football", "pay-per-view"]))
        XCTAssertTrue(tags("US: GOLF CHANNEL").isSuperset(of: ["sports", "golf"]))
    }

    func testLeagueEventRowsGetTheirSportAndLiveEvents() {
        let result = tags("(Apple) (MLS) 004 |  Seattle vs. Salt Lake  (\(LiveTVEventStamp.upcoming().stamp))", groups: ["US| MLS PPV ⁽ᴮᴷ⁾"])
        XCTAssertTrue(result.isSuperset(of: ["live-events", "football", "sports", "pay-per-view"]), "\(result)")
    }

    func testEventSportComesFromTheCompetitionInTheTitle() {
        let result = tags("Peacock 012 | Premier League: Arsenal vs Chelsea (\(LiveTVEventStamp.upcoming().stamp))", groups: ["US| PEACOCK EVENTS PPV ⱽᴵᴾ"])
        XCTAssertTrue(result.isSuperset(of: ["live-events", "football", "sports"]), "\(result)")
        XCTAssertFalse(tags("Premier League: Arsenal vs Chelsea").contains("live-events"))
    }

    func testRadioComesFromTheGroupNotAChannelNamedRadioCanada() {
        XCTAssertFalse(tags("CA FR: ICI RADIO CANADA TELE MONCTON FHD", groups: ["CA| DOCUMENTARY TV FR"]).contains("radio"))
        XCTAssertTrue(tags("Some Station", groups: ["UK| RADIO"]).contains("radio"))
    }

    func testUltraHDFollowsTheNameClaimAndTheMeasuredResolution() {
        XCTAssertTrue(tags("US EN: MOVIES 4K").contains("4k"))
        XCTAssertTrue(tags("US EN: MOVIES UHD").contains("4k"))
        XCTAssertFalse(tags("US EN: MOVIES HD").contains("4k"))
        XCTAssertFalse(tags("US EN: MOVIES 4K", measured: .fullHD).contains("4k"), "measured below 2000 lines removes the claim")
        XCTAssertTrue(tags("US EN: MOVIES", measured: .ultraHD).contains("4k"), "measured 4K counts without the tag")
    }

    func testProviderCountryAndLanguageNamesAndCodesAreRead() {
        let model = LiveTVModel(channels: [
            channel("a", "Plain", country: "United Kingdom", language: "eng"),
            channel("b", "Plain", country: "UK;IE", language: "Arabic"),
            channel("c", "Plain", country: "SA")
        ])
        XCTAssertTrue(Set(LiveTVChannelTagIndex.storedTagIDs(of: model.channel(id: "a")!)).isSuperset(of: ["united-kingdom", "english"]))
        XCTAssertTrue(Set(LiveTVChannelTagIndex.storedTagIDs(of: model.channel(id: "b")!)).isSuperset(of: ["united-kingdom", "ireland", "arabic"]))
        XCTAssertTrue(Set(LiveTVChannelTagIndex.storedTagIDs(of: model.channel(id: "c")!)).isSuperset(of: ["saudi-arabia", "arabic"]))
    }

    func testSectionMarkersCarryNoTags() {
        let marker = channel("m", "##### TSN SPORT ᶠᴴᴰ ⁶⁰ᶠᵖˢ #####", groups: ["CA| TSN SPORT ᶠᴴᴰ ⁶⁰ᶠᵖˢ"])
        XCTAssertTrue(marker.isSectionMarker)
        XCTAssertEqual(LiveTVChannelTagIndex.storedTagIDs(of: marker), [])
    }

    func testGuideCategoriesVoteForGenresByMajority() {
        func program(_ id: String, _ categories: [String]) -> LiveTVProgram {
            LiveTVProgram(
                id: id, channelID: "c", title: "t", subtitle: "", start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 60),
                details: LiveTVProgramDetails(categories: categories))
        }
        let votes = LiveTVChannelTagging.guideGenreVotes(["c": [
            program("1", ["Sports"]), program("2", ["Sports", "News"]), program("3", ["Sports"]), program("4", ["Movie"]), program("5", [])
        ]])
        XCTAssertEqual(votes["c"], ["sports"], "News 1/4 and Movies 1/4 are minorities; the uncategorised programme is not counted")
    }

    func testIndexIntersectsTagsAndCountsOnlyChannelsWithAll() {
        let model = LiveTVModel(channels: [
            channel("a", "CA EN: CTV HD", groups: ["CA| NEWS TV EN"]), channel("b", "CA EN: CBC HD", groups: ["CA| NEWS TV EN"]),
            channel("c", "US EN: CNN 4K", groups: ["US| NEWS ᶠᴴᴰ ⁶⁰ᶠᵖˢ"]), channel("d", "CA EN: TSN 4K", groups: ["CA| SPORT"])
        ])
        let channels = model.channels
        let index = LiveTVChannelTagIndex.build(channels: channels, measuredResolution: { _ in nil })
        let none = LiveTVLiveTagMembers()
        func ids(_ tags: [String]) -> [String] { index.positions(matching: tags, channels: channels, live: none).map { channels[$0].id } }
        XCTAssertEqual(ids(["canada", "news"]), ["a", "b"])
        XCTAssertEqual(ids(["news", "4k"]), ["c"])
        XCTAssertEqual(ids(["canada", "news", "4k"]), [])
        XCTAssertEqual(ids(["sports", "4k", "canada"]), ["d"])
        XCTAssertEqual(ids([]), [])
        XCTAssertEqual(ids(["unknown-tag"]), [])
    }

    func testLiveTagsFollowFavouritesAndRecentsWithoutRebuilding() {
        let model = LiveTVModel(channels: [
            channel("a", "CA EN: CTV HD", groups: ["CA| NEWS TV EN"]), channel("b", "CA EN: CBC HD", groups: ["CA| NEWS TV EN"])
        ])
        let channels = model.channels
        let index = LiveTVChannelTagIndex.build(channels: channels, measuredResolution: { _ in nil })
        func ids(_ live: LiveTVLiveTagMembers, _ tags: [String]) -> [String] {
            index.positions(matching: tags, channels: channels, live: live).map { channels[$0].id }
        }
        XCTAssertEqual(ids(.init(favouriteIDs: ["b"]), ["favourite-channels"]), ["b"])
        XCTAssertEqual(ids(.init(favouriteIDs: ["a", "b"]), ["favourite-channels", "canada"]), ["a", "b"])
        XCTAssertEqual(ids(.init(favouriteIDs: ["a"], recentIDs: ["b"]), ["favourite-channels", "recently-watched"]), ["a", "b"],
                       "both are Channels tags, so they widen: favourite or recently watched")
        XCTAssertEqual(ids(.init(recentIDs: ["b"]), ["recently-watched", "news"]), ["b"])
        XCTAssertFalse(index.storedTagIDs.contains("favourite-channels"))
    }

    func testTagIDsFollowTheMockup() {
        XCTAssertEqual(LiveTVFilterTagCatalog.tagID("Boxing & MMA"), "boxing-and-mma")
        XCTAssertEqual(LiveTVFilterTagCatalog.tagID("Canal+"), "canalplus")
        XCTAssertEqual(LiveTVFilterTagCatalog.tagID("24/7"), "24-7")
        XCTAssertEqual(LiveTVFilterTagCatalog.tagID("Pay-per-view"), "pay-per-view")
        XCTAssertEqual(LiveTVFilterTagCatalog.name(for: ["sports", "4k"]), "Sports · 4K")
        XCTAssertEqual(LiveTVFilterTagCatalog.name(for: ["favourite-channels", "united-kingdom"]), "Favourites · UK")
    }

    func testPickerOffersOnlyTagsTheLineupHasAndPutsTheRegionFirst() {
        let model = LiveTVModel(channels: [
            channel("a", "CA EN: CTV HD", groups: ["CA| NEWS TV EN"]), channel("b", "CA FR: AHC", groups: ["CA| DOCUMENTARY TV FR"])
        ])
        let sections = model.filterTagSections(region: "CA")
        let all = sections.flatMap(\.tags)
        XCTAssertEqual(sections.first?.id, LiveTVFilterTagSection.suggestedID)
        XCTAssertEqual(sections.first?.tags.first?.tag.id, "canada", "the viewer's region leads Suggested")
        XCTAssertFalse(all.contains { $0.tag.id == "formula-1" }, "no channel carries it")
        XCTAssertFalse(all.contains { $0.tag.id == "united-kingdom" })
        XCTAssertEqual(all.first { $0.tag.id == "news" }?.count, 1)
        XCTAssertEqual(sections.first { $0.id == "countryRegion" }?.tags.first { $0.tag.id == "canada" }?.count, 2)
        XCTAssertTrue(all.contains { $0.tag.id == "favourite-channels" && $0.count == 0 }, "live tags are always offered")
        XCTAssertEqual(model.filterTagSections(query: "fre").flatMap(\.tags).map(\.tag.id), ["french"])
        XCTAssertFalse(model.filterTagSections(query: "fre").contains { $0.id == LiveTVFilterTagSection.suggestedID }, "no Suggested while searching")
    }

    private func channel(
        _ id: String, _ name: String, groups: [String] = [], country: String? = nil, language: String? = nil
    ) -> LiveTVChannel {
        .init(id: id, number: id.unicodeScalars.first.map { Int($0.value) } ?? 1, name: name, category: groups.first ?? "News", symbol: "tv", accent: 0,
              source: .iptv, tagline: "", language: language, country: country, groups: groups.isEmpty ? nil : groups)
    }
}
