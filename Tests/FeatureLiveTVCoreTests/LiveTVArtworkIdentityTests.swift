import Foundation
import MetadataKit
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVArtworkIdentityTests: XCTestCase {
    private func row(_ name: String, source: String = "first", id: String = "1", guideID: String? = nil,
                     guideName: String? = nil, language: String? = nil, country: String? = nil,
                     groups: [String] = [], symbol: String = "tv") -> LiveTVChannel {
        LiveTVChannel(id: id, number: 1, name: name, category: "Live TV", symbol: symbol,
                               accent: 0, source: .iptv, tagline: "", guideID: guideID, guideName: guideName,
                               playlistSourceID: source, language: language, country: country, groups: groups)
    }

    func testEquivalentInputsDoNotMergeChannelKeys() throws {
        let a = LiveTVLogoRequest(channel: row("CA: Northern Fixture HD", guideID: "opaque-a"))
        let b = LiveTVLogoRequest(channel: row("CA| NORTHERN FIXTURE", source: "second", guideID: "opaque-b"))
        XCTAssertEqual(try XCTUnwrap(a.artworkIdentity), b.artworkIdentity)
        XCTAssertNotEqual(a.key, b.key)
        XCTAssertNotEqual(a.identity, b.identity)
        XCTAssertNil(LiveTVLogoRequest(identity: a.identity, query: a.query, matchesAutomatically: false).artworkIdentity)
    }

    func testRegionLanguageAndFeedBoundaries() throws {
        let key = try XCTUnwrap(LiveTVArtworkIdentity(row("CA: North Ridge", language: "en")))
        XCTAssertEqual(key, LiveTVArtworkIdentity(row("CA EN: NORTH RIDGE")))
        XCTAssertNotEqual(key, LiveTVArtworkIdentity(row("CA FR: North Ridge")))
        XCTAssertNotEqual(key, LiveTVArtworkIdentity(row("US: North Ridge", language: "en")))
        let east = try XCTUnwrap(LiveTVArtworkIdentity(row("US: North Ridge", guideID: "a@east")))
        XCTAssertEqual(east, LiveTVArtworkIdentity(row("US: North Ridge", guideID: "b@EAST")))
        XCTAssertNotEqual(east, LiveTVArtworkIdentity(row("US: North Ridge", guideID: "a@west")))
        XCTAssertNotEqual(east, LiveTVArtworkIdentity(row("US: North Ridge")))
    }

    func testNoSharingForConflictsOrIncompleteEvidence() {
        let cases = [row("North Ridge"), row("CA: North Ridge", country: "US"),
                     row("CA: North Ridge", groups: ["US| Drama"]), row("CA EN: North Ridge", language: "FR"),
                     row("US: North Ridge", guideName: "Other Ridge"), row("US: North Ridge", symbol: "radio"),
                     row("US: Live Sports"), row("US: 1234"), row("US: https://fixture.invalid/"),
                     row("CA: " + String(repeating: "X", count: 513)), row("US: 24/7 North Ridge"),
                     row("US (WNBA 014) | North vs South (2026-08-03 14:00:00)"),
                     row("CA: North Ridge", groups: Array(repeating: "CA| Drama", count: 33))]
        for (index, item) in cases.enumerated() { XCTAssertNil(LiveTVArtworkIdentity(item), "case \(index)") }
    }

    func testDistinctMarketsDialNumbersShiftsSignsAndBrandsDoNotCollapse() throws {
        let suffixes = ["", " 2", " 3", "+", " +1", " Toronto", " London", " (WAAA)", " (WAAA-DT2)", " 4.2", " 42"]
        let keys = suffixes.compactMap { LiveTVArtworkIdentity(row("CA: Northern Fixture" + $0)) }
        XCTAssertEqual(keys.count, suffixes.count)
        XCTAssertEqual(Set(keys).count, suffixes.count)
    }

    func testEvidenceAndRefreshAreRequiredForReuse() throws {
        let key = try XCTUnwrap(LiveTVArtworkIdentity(row("CA: Northern Fixture")))
        let date = Date(timeIntervalSince1970: 100)
        let a = LiveTVTMDbCandidate(networkID: 1, networkName: "Northern Fixture", confidence: 1, rule: .exactName)
        let b = LiveTVTMDbCandidate(networkID: 2, networkName: "Northern Fixture", confidence: 1, rule: .exactName)
        var lookup = LiveTVArtworkLookup<Int>()
        lookup.record(7, for: nil, date: date, candidates: [a])
        lookup.record(8, for: key, date: date, candidates: [])
        XCTAssertNil(lookup.result(for: nil, date: date, candidates: [a]))
        XCTAssertNil(lookup.result(for: key, date: date, candidates: []))
        lookup.record(1, for: key, date: date, candidates: [a])
        XCTAssertEqual(lookup.result(for: key, date: date, candidates: [a]), 1)
        XCTAssertNil(lookup.result(for: key, date: date, candidates: [b]))
        XCTAssertNil(lookup.result(for: key, date: date, candidates: [a, b]))
        XCTAssertNil(lookup.result(for: key, date: date.addingTimeInterval(1), candidates: [a]))
        XCTAssertNil(LiveTVArtworkLookup<Int>().result(for: key, date: date, candidates: [a]))
    }

    func testWikiDirectoryRefreshAndAmbiguity() throws {
        let one = WikidataLogoEntry(qid: "Q1", label: "North Ridge", altLabels: [], file: "North.svg")
        let two = WikidataLogoEntry(qid: "Q2", label: "North Ridge", altLabels: [], file: "Other.svg")
        let a = LiveTVLogoRequest(channel: row("CA: North Ridge"))
        let b = LiveTVLogoRequest(channel: row("CA| North Ridge HD", source: "other"))
        var lookup = LiveTVArtworkLookup<WikidataLogoEntry>()
        let date = Date(timeIntervalSince1970: 100)
        let matcher = LiveTVWikidataLogoMatcher(entries: [one])
        XCTAssertEqual(matcher.match(a, country: "CA", date: date, lookup: &lookup), one)
        XCTAssertEqual(matcher.match(b, country: "CA", date: date, lookup: &lookup), one)
        let refreshed = LiveTVWikidataLogoMatcher(entries: [two])
        XCTAssertEqual(refreshed.match(b, country: "CA", date: date.addingTimeInterval(1), lookup: &lookup), two)
        let ambiguous = LiveTVWikidataLogoMatcher(entries: [one, two])
        XCTAssertNil(ambiguous.match(a, country: "CA", date: date, lookup: &lookup))
    }

    func testProviderEvidenceMustAgreeAndNeverCarriesLocatorData() throws {
        let expected = try XCTUnwrap(LiveTVArtworkIdentity(row("CA EN: North Ridge")))
        for name in ["CA FR: North Ridge", "US EN: North Ridge", "Other Ridge", "https://fixture.invalid/image"] {
            let request = LiveTVLogoRequest(channel: row("CA EN: North Ridge", guideName: name))
            XCTAssertNil(request.artworkIdentity, name)
        }
        for id in ["opaque@", "x@east@west", "x@east/1", "x@" + String(repeating: "a", count: 65)] {
            XCTAssertNil(LiveTVLogoRequest(channel: row("CA EN: North Ridge", guideID: id)).artworkIdentity)
        }
        let supplied = row("CA EN: North Ridge HD", source: "private-source", id: "private-row",
                           guideID: "opaque-id", guideName: "North Ridge")
        XCTAssertEqual(LiveTVLogoRequest(channel: supplied).artworkIdentity, expected)
    }

    func testEquallyStrongWikiItemsFailClosedInEitherOrder() {
        let one = WikidataLogoEntry(qid: "Q1", label: "North Ridge", altLabels: [], file: "North.svg")
        let two = WikidataLogoEntry(qid: "Q2", label: "North Ridge", altLabels: [], file: "Other.svg")
        let request = LiveTVLogoRequest(channel: row("CA: North Ridge"))
        for entries in [[one, two], [two, one]] {
            let matcher = LiveTVWikidataLogoMatcher(entries: entries)
            var cache = LiveTVArtworkLookup<WikidataLogoEntry>()
            XCTAssertNil(matcher.match(request, country: "CA", date: .distantPast, lookup: &cache))
            XCTAssertNil(matcher.match(request.query, country: "CA"))
        }
    }

    func testPrimaryLabelBeatsAnEquallyStrongAliasInEitherOrder() {
        let primary = WikidataLogoEntry(qid: "Q1", label: "North Ridge", altLabels: [], file: "North.svg")
        let alias = WikidataLogoEntry(qid: "Q2", label: "North Ridge TV", altLabels: ["North Ridge"], file: "Other.svg")
        let request = LiveTVLogoRequest(channel: row("CA: North Ridge"))
        for entries in [[primary, alias], [alias, primary]] {
            let matcher = LiveTVWikidataLogoMatcher(entries: entries)
            var lookup = LiveTVArtworkLookup<WikidataLogoEntry>()
            XCTAssertEqual(matcher.match(request.query, country: "CA"), primary)
            XCTAssertEqual(matcher.match(request, country: "CA", date: .distantPast, lookup: &lookup), primary)
        }
    }

    func testRequestEqualityReflectsWhetherProviderEvidenceCanBeReused() {
        let a = LiveTVLogoRequest(channel: row("CA: North Ridge", guideID: "opaque@east"))
        let b = LiveTVLogoRequest(channel: row("CA: North Ridge", guideID: "other@EAST"))
        let c = LiveTVLogoRequest(channel: row("CA: North Ridge", guideID: "opaque@west"))
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertNotEqual(a, LiveTVLogoRequest(identity: a.identity, query: a.query, matchesAutomatically: true))
    }

    func testUnrelatedWikiDirectoryCannotReuseAnItemAtTheSameTimestamp() {
        let first = WikidataLogoEntry(qid: "Q1", label: "North Ridge", altLabels: [], file: "North.svg")
        let second = WikidataLogoEntry(qid: "Q2", label: "North Ridge", altLabels: [], file: "Other.svg")
        let request = LiveTVLogoRequest(channel: row("CA: North Ridge"))
        var cache = LiveTVArtworkLookup<WikidataLogoEntry>()
        for item in [first, second, first] {
            let matcher = LiveTVWikidataLogoMatcher(entries: [item])
            XCTAssertEqual(matcher.match(request, country: "CA", date: .distantPast, lookup: &cache), item)
        }
    }

    func testLargeMixedLineupHasOneKeyPerMarketAndServiceWithoutAddingRows() {
        let names = (0..<200).map { "Fixture Ridge \($0 + 1)" }
        var keys = Set<LiveTVArtworkIdentity>()
        var rowKeys = Set<LiveTVChannelLogoKey>()
        for provider in 0..<12 {
            for country in ["US", "CA"] {
                for name in names {
                    let item = row(country + (provider.isMultiple(of: 2) ? ": " : "| ") + name,
                                   source: String(provider), id: country + name)
                    let request = LiveTVLogoRequest(channel: item)
                    if let identity = request.artworkIdentity { keys.insert(identity) }
                    rowKeys.insert(request.key)
                }
            }
        }
        XCTAssertEqual(rowKeys.count, 4_800)
        XCTAssertEqual(keys.count, 400)
    }
}
