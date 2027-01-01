import CoreModels
import XCTest
@testable import FeatureLiveTVCore

/// Combining channels from lists nobody has seen. A wrong merge hides a channel and a missed one only shows it twice, so every
/// difference the rules cannot explain must keep rows apart. Names, labels and guide IDs here are invented on purpose.
@MainActor
final class LiveTVUnknownGuideMergeTests: XCTestCase {
    private struct Row {
        var name: String
        var group: String
        var guideID: String?
        var list = "a"
    }

    /// Clusters of row positions, read as the catalog reads them (tidied names) or as the list writes them.
    private func clusters(_ rows: [Row], tidied: Bool, order: [Int]? = nil) -> Set<Set<Int>> {
        let channels = (order ?? Array(rows.indices)).map { index -> LiveTVChannel in
            let row = rows[index]
            let split = IPTVChannelName.split(row.name, groups: [row.group])
            let raw = LiveTVChannel(
                id: String(index), number: index + 1, name: row.name, category: row.group, symbol: "tv", accent: 0, source: .iptv,
                tagline: "", guideID: row.guideID, configuredSourceID: row.list, groups: [row.group])
            guard tidied else { return raw }
            var classifier = LiveTVLineupClassifier()
            return LiveTVChannel(
                id: String(index), number: index + 1, name: split.name, category: row.group, symbol: "tv", accent: 0,
                source: .iptv, tagline: "", guideID: row.guideID, configuredSourceID: row.list,
                language: split.tags.lazy.compactMap(\.language).first,
                country: LiveTVLineupPlace.statedCountry(of: raw, tags: split.tags, classifier: &classifier),
                groups: [row.group], tags: split.tags)
        }
        return Set(LiveTVChannelDeduplicator.deduplicate(channels: channels).logicalChannels.map { Set($0.allChannelIDs.compactMap(Int.init)) })
    }

    /// Whether the same row in two providers' lists combines. Inside one list nothing ever does.
    private func assertMerge(_ expected: Bool, _ left: Row, _ right: Row, file: StaticString = #filePath, line: UInt = #line) {
        for tidied in [true, false] {
            for order in [[0, 1], [1, 0]] {
                var other = right
                other.list = left.list
                XCTAssertEqual(clusters([left, other], tidied: tidied, order: order).count, 2, "one list: \(left) / \(other)", file: file, line: line)
                other.list = left.list == "a" ? "b" : "a"
                let count = clusters([left, other], tidied: tidied, order: order).count
                XCTAssertEqual(count, expected ? 1 : 2, "\(left) / \(right) tidied=\(tidied) order=\(order)", file: file, line: line)
            }
        }
    }

    private let places: [(prefix: String, group: String, domain: String)] = [
        ("US: ", "US| GENERAL", "us"), ("CA EN: ", "CA| GENERAL", "ca"), ("UK: ", "UK| GENERAL", "uk"), ("DE: ", "DE| GENERAL", "de"),
        ("PT: ", "PT| GENERAL", "pt"), ("CH: ", "CH| SWITZERLAND", "ch"), ("HINDI: ", "ASIA| HINDI TV", "in"), ("", "Entertainment", "us")
    ]

    func testAnUnknownWordKeepsRowsApartEvenUnderOneGuideID() {
        for place in places {
            for word in ["ZORB", "ZORB 2", "2", "VELTRA", "KIDZ", "NOIR", "II", "+", "+1", "+3", "Ω", "Южный", "日本"] {
                for list in ["a", "b"] {
                    let plain = Row(name: place.prefix + "ALPINE RIDGE", group: place.group, guideID: "AlpineRidge.\(place.domain)")
                    for name in ["ALPINE RIDGE \(word)", "ALPINE RIDGE \(word) HD"] {
                        assertMerge(false, plain, Row(name: place.prefix + name, group: place.group, guideID: plain.guideID, list: list))
                    }
                }
            }
        }
    }

    /// Every kind of row a list can hold, with identical copies.
    private func mixedList(_ list: String) -> [Row] {
        places.flatMap { place in
            ["", " HD", " HD", " 4K", " (BK) RAW", " EAST", " WEST", " 2", " 2 HD", " +1", " (ZORB)", " USA"].flatMap { suffix in
                [nil, "Alpine.\(place.domain)"].map { Row(name: place.prefix + "ALPINE RIDGE" + suffix, group: place.group, guideID: $0, list: list) }
            }
        } + ["US: NBC 10 (WCAU) PHILADELPHIA HD", "US: NBC 10 (WCAU) PHILADELPHIA HD", "US: 24/7 ZORB", "US: 24/7 ZORB HD"].map {
            Row(name: $0, group: "US| GENERAL", list: list)
        }
    }

    func testOneListNeverCombinesWithItself() {
        let rows = mixedList("a")
        for tidied in [true, false] { XCTAssertEqual(clusters(rows, tidied: tidied), Set(rows.indices.map { [$0] })) }
    }

    /// The strictest control: against a copy of itself, a row may only join a row that is written the same apart from its quality.
    func testAListAndItsCopyPairRowForRow() {
        let rows = mixedList("a") + mixedList("b")
        let half = rows.count / 2
        for tidied in [true, false] {
            let found = clusters(rows, tidied: tidied)
            for cluster in found {
                XCTAssertLessThanOrEqual(cluster.count, 2)
                guard cluster.count == 2, let left = cluster.min(), let right = cluster.max() else { continue }
                XCTAssertEqual(left + half, right, "\(rows[left].name) joined \(rows[right].name)")
            }
            XCTAssertGreaterThan(found.filter { $0.count == 2 }.count, half / 2)
        }
    }

    /// Rows filed under a region name no country, so the label before the name has to agree too.
    func testARegionCountsOnlyWithTheSameLabel() {
        for group in ["AFR| PREMIUM", "ASIA| VIP", "AR| EXCLUSIVE", "CR| ISLANDS"] {
            assertMerge(true, Row(name: "ZORB: ALPINE RIDGE", group: group), Row(name: "ZORB: ALPINE RIDGE HD", group: group))
            assertMerge(false, Row(name: "ZORB: ALPINE RIDGE", group: group), Row(name: "VELT: ALPINE RIDGE", group: group))
            assertMerge(false, Row(name: "ZORB: ALPINE RIDGE", group: group), Row(name: "ALPINE RIDGE", group: group))
        }
        assertMerge(false, Row(name: "ZORB: ALPINE RIDGE", group: "AFR| PREMIUM"), Row(name: "ZORB: ALPINE RIDGE", group: "ASIA| PREMIUM"))
    }

    /// Many lists write no country anywhere. There a name proves nothing by itself, but the same name and guide ID do.
    func testAListWithoutPlacesCombinesByNameAndGuideIDTogether() {
        for id in ["AlpineRidge.tv", "0a1b2c3d4e5f60718293a4b5c6d7e8f9", "USZZ70000412", "692057"] {
            let row = Row(name: "Alpine Ridge", group: "Nature", guideID: id)
            assertMerge(true, row, Row(name: "Alpine Ridge HD", group: "Outdoors", guideID: id))
            assertMerge(false, row, Row(name: "Alpine Ridge", group: "Nature"))
            assertMerge(false, row, Row(name: "Alpine Ridge", group: "Nature", guideID: "Zorb.tv"))
            assertMerge(false, row, Row(name: "Alpine Ridge Kids", group: "Nature", guideID: id))
        }
    }

    func testANameOfOnlyCategoryWordsNeedsTheSameGuideID() {
        let row = Row(name: "DE: SPORT 1", group: "DE| SPORT", guideID: "Sport1.de")
        assertMerge(true, row, Row(name: "DE: SPORT 1 HD", group: "DE| SPORT", guideID: "Sport1.de"))
        assertMerge(false, row, Row(name: "DE: SPORT 1 HD", group: "DE| SPORT"))
        assertMerge(false, row, Row(name: "DE: SPORT 1 HD", group: "DE| SPORT", guideID: "Other.de"))
    }

    func testAnUnknownBracketedNoteKeepsRowsApart() {
        for place in places {
            for note in ["(ZORB)", "[VELTRA]", "(ALT CAST)", "(SIGNED)", "(GREEK)", "[RUSSIAN]"] {
                assertMerge(false, Row(name: place.prefix + "ALPINE RIDGE", group: place.group),
                            Row(name: place.prefix + "ALPINE RIDGE \(note) HD", group: place.group))
            }
        }
        // One letter names a language, except in US and Canadian lists, where it names the supplier.
        for place in places where !["US: ", "CA EN: ", "HINDI: ", ""].contains(place.prefix) {
            assertMerge(false, Row(name: place.prefix + "ALPINE RIDGE (E)", group: place.group), Row(name: place.prefix + "ALPINE RIDGE (F)", group: place.group))
            assertMerge(false, Row(name: place.prefix + "ALPINE RIDGE", group: place.group), Row(name: place.prefix + "ALPINE RIDGE (F) HD", group: place.group))
            assertMerge(true, Row(name: place.prefix + "ALPINE RIDGE", group: place.group), Row(name: place.prefix + "ALPINE RIDGE (R)", group: place.group))
        }
        assertMerge(true, Row(name: "US: ALPINE RIDGE (H)", group: "US| GENERAL"), Row(name: "US: ALPINE RIDGE (D)", group: "US| GENERAL"))
    }

    func testAWordThatStartsWithAnotherIsNotItsAbbreviation() {
        for (short, long) in [("CARTOON", "CARTOONITO"), ("STAR", "STARZ"), ("ALPINE NEWS", "ALPINE NEWSMAX"), ("ZORB CINE", "ZORB CINEMAX"),
                              ("ALPINE KID", "ALPINE KIDZONE"), ("VEL TRA", "VEL TRAVEL")] {
            assertMerge(false, Row(name: "UK: \(short)", group: "UK| GENERAL", guideID: "Shared.uk"), Row(name: "UK: \(long)", group: "UK| GENERAL", guideID: "Shared.uk"))
        }
        assertMerge(false, Row(name: "UK: NAT GEO ZORB", group: "UK| DOCS", guideID: "Zorb.uk"),
                    Row(name: "UK: NATIONAL GEOGRAPHIC ZORB", group: "UK| DOCS", guideID: "Zorb.uk"))
    }

    func testGroupsOfDifferentPlacesKeepOneBrandApart() {
        let groups = ["ASIA| ENGLISH TV", "AFR| PREMIUM", "CR| ISLANDS", "LATAM| PREMIUM", "SCANDI| PREMIUM", "OCEANIA| PREMIUM", "US| GENERAL", "BE| GENERAL"]
        for brand in ["ALPINE", "ALPINE RIDGE"] {
            for (index, left) in groups.enumerated() {
                for right in groups[(index + 1)...] {
                    for list in ["a", "b"] { assertMerge(false, Row(name: brand, group: left), Row(name: brand, group: right, list: list)) }
                }
                assertMerge(true, Row(name: brand + " HD", group: left), Row(name: brand + " 4K", group: left))
            }
        }
        // Quality and genre labels are not places.
        assertMerge(false, Row(name: "ALPINE RIDGE", group: "MOVIES| PREMIUM"), Row(name: "ALPINE RIDGE HD", group: "4K| PREMIUM"))
        // A region is not proof of one of its countries.
        assertMerge(false, Row(name: "ALPINE RIDGE", group: "ASIA| ENGLISH TV"), Row(name: "IN: ALPINE RIDGE", group: "IN| INDIA", guideID: nil, list: "b"))
    }

    func testAFeedForAnotherCountryAndAGroupsTimeShiftKeepRowsApart() {
        for word in ["USA", "UK", "CANADA"] {
            assertMerge(false, Row(name: "HINDI: ALPINE RIDGE", group: "ASIA| HINDI TV", guideID: "Alpine.in"),
                        Row(name: "HINDI: ALPINE RIDGE \(word)", group: "ASIA| HINDI TV", guideID: "Alpine.in"))
        }
        assertMerge(true, Row(name: "US: ALPINE RIDGE USA", group: "US| GENERAL", guideID: "Alpine.us"), Row(name: "US: ALPINE RIDGE", group: "US| GENERAL", guideID: "Alpine.us"))
        assertMerge(false, Row(name: "ALPINE RIDGE", group: "AR| ALPINE"), Row(name: "ALPINE RIDGE", group: "AR| ALPINE +6H USA"))
    }

    func testOneListNamingALanguageOnOnlyOneRowMeansTwoFeeds() {
        for (country, languages) in [("CH", ["DE", "FR", "IT"]), ("BE", ["FR", "NL"]), ("CA", ["FR"])] {
            for language in languages {
                assertMerge(false, Row(name: "\(country): ALPINE RIDGE", group: "\(country)| GENERAL"), Row(name: "\(country) \(language): ALPINE RIDGE", group: "\(country)| GENERAL"))
            }
        }
    }

    func testARowThatCouldBelongToTwoPlacesJoinsNeither() {
        let rows = [Row(name: "ALPINE RIDGE", group: "AFR| PREMIUM"), Row(name: "ALPINE RIDGE", group: "SCANDI| PREMIUM", list: "b"),
                    Row(name: "ALPINE RIDGE HD", group: "Entertainment"), Row(name: "ALPINE RIDGE 4K", group: "Entertainment", list: "b")]
        for order in [[0, 1, 2, 3], [2, 0, 3, 1], [3, 2, 1, 0], [1, 3, 0, 2]] {
            for tidied in [true, false] { XCTAssertEqual(clusters(rows, tidied: tidied, order: order), [[0], [1], [2], [3]]) }
        }
    }

    /// Whatever a list looks like, copies that differ only in quality still combine.
    func testQualityWordsCombineInEveryPlaceAndPosition() {
        for place in places {
            let plain = Row(name: place.prefix + "ALPINE RIDGE", group: place.group)
            for quality in ["HD", "FHD", "4K", "UHD", "HEVC", "RAW", "ᴴᴰ", "ᴿᴬᵂ ⁶⁰ᶠᵖˢ", "(HD)", "[4K]", "HD BACKUP", "SD", "1080P"] {
                // The last one writes no place at all.
                assertMerge(!place.prefix.isEmpty, plain, Row(name: "\(plain.name) \(quality)", group: place.group))
            }
        }
    }

    /// Lists reuse country codes, so the group decides what one means, before and after the name is tidied.
    func testAReusedCountryCodeIsReadWithItsGroup() {
        assertMerge(true, Row(name: "SR: ALPINE 1", group: "SR| SERBIA VIP"), Row(name: "RS: ALPINE 1 HD", group: "SR| SERBIA HD"))
        assertMerge(true, Row(name: "BH: ALPINE 1", group: "BH| BOSNIA VIP"), Row(name: "BA: ALPINE 1 HD", group: "BH| BOSNIA HD"))
        assertMerge(false, Row(name: "NO: ALPINE 3+", group: "DK| SPORTS"), Row(name: "DK: ALPINE 3+", group: "DK| SPORTS"))
        assertMerge(false, Row(name: "SR: ALPINE 1", group: "SR| SERBIA"), Row(name: "SR: ALPINE 1", group: "SURINAME", list: "b"))
        assertMerge(false, Row(name: "AR: ALPINE 1", group: "AR| EGYPT"), Row(name: "AR: ALPINE 1", group: "ARGENTINA", list: "b"))
        assertMerge(true, Row(name: "DE: ALPINE TV FILM", group: "DE| FILM", guideID: "AlpineFilm.de"), Row(name: "DE: ALPINETV FILM HD", group: "DE| FILM", guideID: "AlpineFilm.de"))
    }

    func testTheGroupDecidesWhatACountryLabelMeans() {
        func country(_ name: String, _ group: String) -> String? {
            let row = LiveTVChannel(id: "a", number: 1, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "", groups: [group])
            var classifier = LiveTVLineupClassifier()
            return LiveTVLineupPlace.statedCountry(of: row, tags: IPTVChannelName.split(name, groups: [group]).tags, classifier: &classifier)
        }
        XCTAssertEqual(country("CA: ALPINE 14 FRESNO", "US| LATIN"), "US")
        // Every state whose code is also a country's: Indiana, Georgia, Delaware, Colorado…
        for state in ["AL", "AR", "AZ", "CO", "DE", "GA", "ID", "IL", "IN", "KY", "MA", "MD", "ME", "MN", "MO", "MS", "MT", "NC", "NE", "PA", "SC", "SD", "TN", "VA"] {
            XCTAssertEqual(country("\(state): ALPINE 14", "US| LATIN"), "US", state)
        }
        XCTAssertEqual(country("CA: ALPINE 14", "CA| GENERAL"), "CA")
        for province in ["NL", "PE", "SK"] { XCTAssertEqual(country("\(province): ALPINE 14", "CA| GENERAL"), "CA", province) }
        XCTAssertEqual(country("NO: ALPINE 3+", "DK| SPORTS"), "NO", "a label that means one country wins over the group")
        XCTAssertEqual(country("SR: ALPINE 1", "SR| SERBIA"), "RS")
        XCTAssertEqual(country("BH: ALPINE 1", "BH| BOSNIA"), "BA")
        XCTAssertNotEqual(country("AR: ALPINE 1", "AR| EGYPT"), "AR")
        XCTAssertEqual(country("BE: ALPINE 1", "Entertainment"), "BE")
        XCTAssertNil(country("ALPINE 1", "CA| GENERAL"), "only a label is read here; the group is read elsewhere")
    }

    /// `ALPINE 4` tagged as `ALPINE 2` could be either, so it is a backup of neither.
    func testAGuideIDThatNamesAnotherChannelOfTheListKeepsARowApart() {
        let rows = [
            Row(name: "PT: ALPINE 4", group: "PT| SPORT", guideID: "alpine4.pt"), Row(name: "PT: ALPINE 4 HD", group: "PT| SPORT", list: "b"),
            Row(name: "PT: ALPINE 4 BACKUP", group: "PT| SPORT", guideID: "alpine2.pt"), Row(name: "PT: ALPINE 2", group: "PT| SPORT", guideID: "alpine2.pt"),
            Row(name: "PT: ZORB", group: "PT| DOCS", guideID: "veltra.pt"), Row(name: "PT: ZORB HD", group: "PT| DOCS", guideID: "zorb.pt", list: "b"),
            Row(name: "PT: VELTRA", group: "PT| DOCS")
        ]
        for order in [[0, 1, 2, 3, 4, 5, 6], [2, 3, 6, 4, 5, 1, 0], [6, 5, 4, 3, 2, 1, 0]] {
            for tidied in [true, false] {
                XCTAssertEqual(clusters(rows, tidied: tidied, order: order), [[0, 1], [2], [3], [4], [5], [6]], "tidied=\(tidied) \(order)")
            }
        }
        // A wrong ID on the only row of a name does not stop it from matching another list.
        assertMerge(true, Row(name: "PT: ZORB", group: "PT| DOCS", guideID: "alpine2.pt"), Row(name: "PT: ZORB HD", group: "PT| DOCS", list: "b"))
        // Numbers inside one word are not a slip of the keyboard.
        assertMerge(false, Row(name: "PT: ZORBSPORT1", group: "PT| DOCS", guideID: "zorb.pt"), Row(name: "PT: ZORBSPORT2", group: "PT| DOCS", guideID: "zorb.pt"))
        // An ID nobody else in the list has, or one for the brand, says nothing against the name.
        let brand = [Row(name: "PT: ALPINE", group: "PT| GENERAL", guideID: "alpine.pt"), Row(name: "PT: ALPINE NORTH", group: "PT| GENERAL", guideID: "alpine.pt"),
                     Row(name: "PT: ALPINE NORTH HD", group: "PT| GENERAL", list: "b")]
        for tidied in [true, false] { XCTAssertEqual(clusters(brand, tidied: tidied), [[0], [1, 2]]) }
        // Two IDs that disagree leave it open whether this is one channel.
        assertMerge(false, Row(name: "PT: ALPINE RIDGE", group: "PT| GENERAL", guideID: "ar1.pt"), Row(name: "PT: ALPINE RIDGE HD", group: "PT| GENERAL", guideID: "ridgetv.pt"))
    }

    /// East is not West, one city is not another, and a regional feed is not the national one, even when the list gives them all
    /// one guide ID.
    func testRegionalFeedsNeverCombine() {
        let regions = ["", "EAST", "WEST", "NORTH", "SOUTH", "PACIFIC", "ATLANTIC", "CENTRAL", "PRAIRIES", "ONTARIO", "ALBERTA", "TORONTO",
                       "CALGARY", "MONTREAL", "OTTAWA", "HALIFAX", "NOVA SCOTIA", "BRITISH COLUMBIA", "ZORBVILLE", "UPPER VELTRA"]
        for (prefix, group, domain) in [("CA EN: ", "CA| SPORTS", "ca"), ("US: ", "US| SPORTS", "us"), ("UK: ", "UK| SPORTS", "uk"),
                                        ("DK: ", "DK| SPORTS", "dk"), ("", "Sports", "tv")] {
            for guideID in [nil, "AlpineSports.\(domain)"] {
                let rows = regions.flatMap { region in
                    ["HD", "RAW (BK)"].map { quality in
                        Row(name: prefix + ["ALPINE SPORTS", region, quality].filter { !$0.isEmpty }.joined(separator: " "), group: group, guideID: guideID, list: quality == "HD" ? "a" : "b")
                    }
                }
                let expected = prefix.isEmpty && guideID == nil ? Set(rows.indices.map { [$0] }) : Set(regions.indices.map { Set([$0 * 2, $0 * 2 + 1]) })
                for tidied in [true, false] {
                    var found = clusters(rows, tidied: tidied)
                    // The bare name may be any of the regions, so its two rows may also stay apart. They never join another.
                    if found.isSuperset(of: [[0], [1]]) { found.subtract([[0], [1]]); found.insert(expected.contains([0]) ? [0] : [0, 1]); if expected.contains([1]) { found.insert([1]) } }
                    let wrong = found.filter { !expected.contains($0) }.map { $0.sorted().map { rows[$0].name } }
                    XCTAssertEqual(found, expected, "tidied=\(tidied) id=\(guideID ?? "none") \(wrong)")
                }
            }
        }
    }

    /// A row whose city and station disagree, or that names two stations, is a copy of neither.
    func testARowThatPointsAtTwoStationsStaysApart() {
        let rows = ["US: NBC 10 (WCAU) PHILADELPHIA HD", "US: NBC 10 (WCAU) PHILADELPHIA (A) RAW", "US: NBC 4 (KNBC) LOS ANGELES HD",
                    "US: NBC 4 (KNBC) LOS ANGELES (S) RAW", "US: NBC (WCAU) LOS ANGELES, CA (D) RAW", "US: NBC 2 (WLBZ) BANGOR HD",
                    "US: NBC 2 (WLBZ) BANGOR (H) RAW", "US: NBC 2 (WLBZ/WCSH) BANGOR / PORTLAND, ME (D) RAW"].enumerated().map {
            Row(name: $0.element, group: "US| NBC", list: [1, 3, 6].contains($0.offset) ? "b" : "a")
        }
        for order in [[0, 1, 2, 3, 4, 5, 6, 7], [7, 4, 6, 2, 0, 1, 3, 5]] {
            for tidied in [true, false] {
                XCTAssertEqual(clusters(rows, tidied: tidied, order: order), [[0, 1], [2, 3], [4], [5, 6], [7]], "tidied=\(tidied) \(order)")
            }
        }
    }

    /// Numbered channels are never copies of each other, whatever their guide IDs say.
    func testNumberedChannelsNeverCombine() {
        for guideID in [nil, "Alpine.ca"] {
            let rows = (1...12).flatMap { number in
                ["CA: ALPINE \(number) RAW", "CA: ALPINE \(number) (BK) RAW", "CA EN: ALPINE\(number) HD"].enumerated().map {
                    Row(name: $0.element, group: "CA| SPORTS", guideID: guideID, list: "list\($0.offset)")
                }
            }
            for tidied in [true, false] {
                XCTAssertEqual(clusters(rows, tidied: tidied), Set((0..<12).map { Set([$0 * 3, $0 * 3 + 1, $0 * 3 + 2]) }), "tidied=\(tidied)")
            }
        }
    }

    /// A package label, or a language read only from a group, does not make a copy another channel.
    func testPackageLabelsAndGroupLanguagesStillCombine() {
        let brands = ["ALPINE RIDGE", "ZORB CINEMA", "VELTRA SPORT", "LAKE DRAMA", "NORTH NOIR", "RIVER KIDZ", "SUMMIT NOW", "HARBOR LIFE", "MEADOW MUSIC"]
        for (country, package) in [("BE", "QX"), ("ES", "TF"), ("DK", "VP"), ("CH", "ZQ")] {
            var rows = brands.map { Row(name: "\(country): \($0) HD", group: "\(country)| GENERAL") }
            rows += brands.map { Row(name: "\(package): \($0)", group: "\(country)| ZORBSAT", list: "b") }
            for tidied in [true, false] { XCTAssertEqual(clusters(rows, tidied: tidied).count, brands.count, "\(package) tidied=\(tidied)") }
        }
        assertMerge(false, Row(name: "ALPINE RIDGE", group: "ASIA| HINDI TV"), Row(name: "ALPINE RIDGE HD", group: "ASIA| ENTERTAINMENT"))
        assertMerge(true, Row(name: "UK: ALPINE RIDGE", group: "UK| GENERAL"), Row(name: "UK EN: ALPINE RIDGE", group: "UK| GENERAL"))
    }

    /// `HINDI`, `HINDI TV` and `HINDI CHANNELS` name one language, so none of them combines with a group that names no language.
    func testAGroupsLanguageCountsWhateverGenericWordFollowsIt() {
        for language in ["HINDI", "ENGLISH", "TAMIL"] {
            for ending in ["", " TV", " CHANNELS", " HD", " ᴴᴰ", " TV HD"] {
                assertMerge(false, Row(name: "ALPINE RIDGE", group: "ASIA| \(language)\(ending)"), Row(name: "ALPINE RIDGE HD", group: "ASIA| ENTERTAINMENT"))
                assertMerge(false, Row(name: "ALPINE RIDGE", group: "ASIA| \(language)\(ending)"), Row(name: "ALPINE RIDGE HD", group: "ASIA| URDU TV"))
            }
        }
    }

    /// The same rows give the same groups whatever order they arrive in, and a merge never contains a pair that is kept apart alone.
    func testGroupsDoNotDependOnRowOrder() {
        var rows: [Row] = []
        for place in places {
            for suffix in ["", " HD", " 4K", " ZORB", " (F)", " (FR)", " USA", " +1", " 2", " 2 HD", " [VELTRA]"] {
                rows.append(Row(name: place.prefix + "ALPINE RIDGE" + suffix, group: place.group, guideID: suffix.contains("H") ? nil : "Alpine.\(place.domain)",
                                list: ["a", "b", "c"][rows.count % 3]))
            }
        }
        for group in ["AFR| PREMIUM", "SCANDI| PREMIUM", "4K| UHD"] { rows.append(Row(name: "ALPINE RIDGE", group: group, guideID: nil, list: "b")) }
        var generator = SplitMix(seed: 20_261_227)
        for tidied in [true, false] {
            let reference = clusters(rows, tidied: tidied)
            for _ in 0..<40 {
                XCTAssertEqual(clusters(rows, tidied: tidied, order: Array(rows.indices).shuffled(using: &generator)), reference)
            }
        }
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
