import XCTest
@testable import CoreModels
@testable import TestSupportPerformance

final class IPTVChannelNameSplitTests: XCTestCase {
    private func split(_ name: String) -> (String, [IPTVChannelTag]) {
        let result = IPTVChannelName.split(name)
        return (result.name, result.tags)
    }

    func testBatchSplitterMatchesIndividualSplits() {
        let cases: [(String, [String])] = [
            ("CA: First HD", ["CA| General"]),
            ("CA: Second SD", ["CA| General"]),
            ("CA: ", ["CA| General"]),
            ("AF: ", ["FR| CANAL+ AFRICA FHD"]),
            ("AF: SPORTS UHD", ["FR| CANAL+ AFRICA FHD"]),
            ("AF: NEWS", ["AF| GENERAL"]),
            ("AF: MOVIES HD", ["FR| CANAL+ AFRICA FHD"]),
            ("TR VIP: ", ["TR| VIP"]),
            ("TR VIP: TRT 1 HD", ["TR| VIP"]),
            ("CA EN: CBC HALIFAX HD", ["CA| ENTERTAINMENT EN"]),
            ("CA EN: CTV MONTRÉAL ᴴᴰ", ["CA| ENTERTAINMENT EN"]),
            (" CA: CBC", ["CA| General"]),
            ("LONGPROVIDERLABEL: BBC HD", ["UK| General"]),
            (": Empty prefix", ["FR| General"]),
            ("No colon HD", []),
            ("", [])
        ]
        var batch = IPTVChannelName.BatchSplitter()
        for (name, groups) in cases + Array(cases.reversed()) {
            let expected = IPTVChannelName.split(name, groups: groups)
            let actual = batch.split(name, groups: groups)
            XCTAssertEqual(actual.name, expected.name, name)
            XCTAssertEqual(actual.tags, expected.tags, name)
        }
    }

    func testSuperscriptGroupsBecomeTagsAndLeaveTheName() {
        XCTAssertEqual(split("CANADA \u{1D34}\u{1D30}/\u{1D3F}\u{1D2C}\u{1D42} \u{2076}\u{2070}\u{1DA0}\u{1D56}\u{02E2}").0, "CANADA")
        XCTAssertEqual(split("CANADA \u{1D34}\u{1D30}/\u{1D3F}\u{1D2C}\u{1D42} \u{2076}\u{2070}\u{1DA0}\u{1D56}\u{02E2}").1, [.hd, .raw, .fps(60)])
        XCTAssertEqual(split("BBC One \u{207D}\u{1D2E}\u{1D37}\u{207E}").0, "BBC One")
        XCTAssertEqual(split("BBC One \u{207D}\u{1D2E}\u{1D37}\u{207E}").1, [.backup])
        XCTAssertEqual(split("Sport \u{1D41}\u{1D34}\u{1D30}").1, [.uhd])
    }

    func testUnknownSuperscriptTokensStayInTheNameAsASCII() {
        XCTAssertEqual(split("CBC \u{1D3A}\u{1D31}\u{1D42}\u{02E2}").0, "CBC NEWs")
        XCTAssertEqual(split("CBC \u{1D3A}\u{1D31}\u{1D42}\u{02E2}").1, [])
    }

    func testPlainDescriptors() {
        XCTAssertEqual(split("CBC HD 60FPS").0, "CBC")
        XCTAssertEqual(split("CBC HD 60FPS").1, [.hd, .fps(60)])
        XCTAssertEqual(split("Movies (4K)").1, [.k4])
        XCTAssertEqual(split("Movies (4K)").0, "Movies")
        XCTAssertEqual(split("Movies UHD").1, [.uhd])
        XCTAssertEqual(split("Movies H D").1, [.hd])
        XCTAssertEqual(split("Movies 1080p").1, [.fhd])
        XCTAssertEqual(split("Movies HEVC HDR").1, [.hdr])
        XCTAssertEqual(split("Movies HEVC HDR").0, "Movies")
        XCTAssertEqual(split("Movies 50fps").1, [.fps(50)])
        XCTAssertEqual(split("Movies HD HD").1, [.hd])
    }

    func testReadsHDAtTheEndOfTaggedFeeds() {
        let fixtures = [
            ("CA EN: BNN HD (R)", "BNN", "CA", "EN"),
            ("CA EN: OMNI HD (CA)", "OMNI", "CA", "EN"),
            ("CA EN: CBC MONTREALHD", "CBC MONTREAL", "CA", "EN"),
            ("CA EN: CBC MONCTON(HD)", "CBC MONCTON", "CA", "EN"),
            ("CA EN: CTV2 WINDSOR HD(R)", "CTV2 WINDSOR", "CA", "EN"),
            ("DE DE: Example Regional HD (DE)", "Example Regional", "DE", "DE"),
            ("FR FR: Example RégionalHD", "Example Régional", "FR", "FR")
        ]
        for (input, name, country, language) in fixtures {
            let actual = split(input)
            XCTAssertEqual(actual.0, name, input)
            XCTAssertEqual(actual.1, [.country(country), .language(language), .hd], input)
        }
    }

    func testReadsBackupAndRedundantCountryOrLanguageAnnotations() {
        let backup = split("CA EN: BNN HD (R) BACKUP")
        XCTAssertEqual(backup.0, "BNN")
        XCTAssertEqual(backup.1, [.country("CA"), .language("EN"), .hd, .backup])

        let sdCountry = split("CA EN: MTV SD (CA)")
        XCTAssertEqual(sdCountry.0, "MTV")
        XCTAssertEqual(sdCountry.1, [.country("CA"), .language("EN")])

        let frenchLang = split("CA FR: UNIS TV (FR)")
        XCTAssertEqual(frenchLang.0, "UNIS TV")
        XCTAssertEqual(frenchLang.1, [.country("CA"), .language("FR")])

        let ukCountry = split("UK: BBC ONE (UK)")
        XCTAssertEqual(ukCountry.0, "BBC ONE")
        XCTAssertEqual(ukCountry.1, [.country("GB")])

        let relay = split("CA EN: CRAVE 1 (R)")
        XCTAssertEqual(relay.0, "CRAVE 1")
        XCTAssertEqual(relay.1, [.country("CA"), .language("EN")])

        let gluedRelay = split("CA EN: SLICE(R)")
        XCTAssertEqual(gluedRelay.0, "SLICE")
        XCTAssertEqual(gluedRelay.1, [.country("CA"), .language("EN")])

        // US single-letter source/relay tags (`(A)`, `(D)`, `(F)`, `(H)`, `(P)`, `(S)`, `(Y)`) before quality tags.
        let nbcH = split("US: NBC NEWS NOW (S) \u{1D3F}\u{1D2C}\u{1D42}")
        XCTAssertEqual(nbcH.0, "NBC NEWS NOW")
        XCTAssertEqual(nbcH.1, [.country("US"), .raw])

        let miamiF = split("US: NBC (WTVJ) Miami (P) HD")
        XCTAssertEqual(miamiF.0, "NBC (WTVJ) Miami")
        XCTAssertEqual(miamiF.1, [.country("US"), .hd])

        // `TV:` in `CA| TV` is a corroborated package prefix, NOT Tuvalu (`.country("TV")`).
        let tvPackage = IPTVChannelName.split("TV: TSN 1 \u{1D3F}\u{1D2C}\u{1D42}", groups: ["CA| TV \u{1D3F}\u{1D2C}\u{1D42} \u{2076}\u{2070}\u{1DA0}\u{1D56}\u{02E2}"])
        XCTAssertEqual(tvPackage.name, "TSN 1")
        XCTAssertEqual(tvPackage.tags, [.package("TV"), .raw])
    }

    func testLettersThatNameALanguageStayOutsideTheUSAndCanada() {
        for (input, expected) in [
            ("PT: FRANCE 24 (F) HD", "FRANCE 24 (F)"), ("CH: ALPINE (I)", "ALPINE (I)"), ("PT: FRANCE 24 (R) HD", "FRANCE 24"),
            ("US: ALPINE (F) HD", "ALPINE")
        ] { XCTAssertEqual(split(input).0, expected, input) }
    }

    func testKeepsUncorroboratedNameEndings() {
        let fixtures = [
            ("CA EN: Station HD (FR)", "Station HD (FR)"),
            ("CA EN: Station HD (LIVE)", "Station HD (LIVE)"),
            ("Station (R)", "Station (R)"),
            ("CA EN: Radio SHAHD", "Radio SHAHD"),
            ("CA EN: RegionalHD", "RegionalHD"),
            ("CA EN: Station RegionalFHD", "Station RegionalFHD"),
            ("Station RegionalHD", "Station RegionalHD"),
            ("CA EN: Station REGIONALhd", "Station REGIONALhd")
        ]
        for (input, expected) in fixtures {
            let actual = split(input)
            XCTAssertEqual(actual.0, expected, input)
            XCTAssertFalse(actual.1.contains(.hd), input)
        }
    }

    func testCanadianGlobalFeedsKeepDistinctNames() {
        let fixtures = [
            ("CA EN: GLOBAL NEWS TORONTO HD", "GLOBAL NEWS TORONTO"),
            ("CA EN: GLOBAL NEWS VANCOUVER HD", "GLOBAL NEWS VANCOUVER"),
            ("CA EN: GLOBAL VANCOUVER", "GLOBAL VANCOUVER"),
            ("CA EN: GLOBAL NEWS NATIONAL HD", "GLOBAL NEWS NATIONAL")
        ]
        for (input, expected) in fixtures { XCTAssertEqual(split(input).0, expected, input) }
    }

    func testRealDigitsAndPlainWordsStayIntact() {
        XCTAssertEqual(split("CHANNEL 4").0, "CHANNEL 4")
        XCTAssertEqual(split("CHANNEL 4").1, [])
        XCTAssertEqual(split("FOX 5 HD").0, "FOX 5")
        XCTAssertEqual(split("FOX 5 HD").1, [.hd])
        XCTAssertEqual(split("BBC One +1").0, "BBC One +1")
        XCTAssertEqual(split("HD").0, "HD")
        XCTAssertEqual(split("Sky Sports 10").0, "Sky Sports 10")
        XCTAssertEqual(split("日本テレビ").0, "日本テレビ")
    }

    func testCountryAndLanguagePrefixes() {
        XCTAssertEqual(split("CA EN: CBC CALGARY HD").0, "CBC CALGARY")
        XCTAssertEqual(split("CA EN: CBC CALGARY HD").1, [.country("CA"), .language("EN"), .hd])
        XCTAssertEqual(split("CA FR: ICI RDI").1, [.country("CA"), .language("FR")])
        XCTAssertEqual(split("US EN: ESPN").0, "ESPN")
        XCTAssertEqual(split("CA| TSN 1").0, "TSN 1")
        XCTAssertEqual(split("CA| TSN 1").1, [.country("CA")])
        XCTAssertEqual(split("|FR| TF1").0, "TF1")
        XCTAssertEqual(split("|FR| TF1").1, [.country("FR")])
        XCTAssertEqual(split("UK| BBC One").1, [.country("GB")])
        XCTAssertEqual(split("UK| BBC One").0, "BBC One")
        XCTAssertEqual(split("CA EN | CBC").1, [.country("CA"), .language("EN")])
    }

    func testInvalidPrefixesStayInTheName() {
        XCTAssertEqual(split("AB: News").0, "AB: News")
        XCTAssertEqual(split("AB: News").1, [])
        XCTAssertEqual(split("CA XX: News").0, "CA XX: News")
        XCTAssertEqual(split("Ca: News").0, "Ca: News")
        XCTAssertEqual(split("CA:").0, "CA:")
    }

    func testASCIIAndUnicodeInputsGiveEqualResults() {
        let pairs: [(String, String)] = [
            ("CANADA \u{1D34}\u{1D30}", "CANADA HD"),
            ("\u{1D9C}\u{1D43} EN: X", "ca EN: X"),
            ("CBC \u{2074}\u{1D3A}", "CBC 4N")
        ]
        for (unicode, ascii) in pairs where unicode.contains(where: { !$0.isASCII }) {
            let left = IPTVChannelName.split(unicode), right = IPTVChannelName.split(ascii)
            XCTAssertEqual(left.name, right.name, unicode)
            XCTAssertEqual(left.tags, right.tags, unicode)
        }
    }

    /// The guide plate shows only the 4K word (4K, UHD or 8K); every other tag stays on the hero and the channel panel.
    func testGuidePlateBadgeIsUltraHighDefinitionOnly() {
        XCTAssertEqual(IPTVChannelTag.ultraHighDefinitionBadge(in: [.hdr, .fps(60), .k4]), .k4)
        XCTAssertEqual(IPTVChannelTag.ultraHighDefinitionBadge(in: [.uhd]), .k4)
        XCTAssertEqual(IPTVChannelTag.ultraHighDefinitionBadge(in: [.k8, .k4]), .k8)
        XCTAssertNil(IPTVChannelTag.ultraHighDefinitionBadge(in: [.hd, .fps(60), .hdr]))
        XCTAssertNil(IPTVChannelTag.ultraHighDefinitionBadge(in: [.country("CA"), .language("EN"), .raw, .backup]))
    }

    func testFrameRateBadgeIsAVerbatimTokenWithoutASpace() {
        XCTAssertEqual(IPTVChannelTag.fps(60).badgeText, "60fps")
        XCTAssertEqual(IPTVChannelTag.fps(120).badgeText, "120fps")
    }

    /// The allocation-free ASCII cleaner must equal the Unicode reference on awkward spacing, pipes, spaced tags and markers.
    func testASCIICleanerMatchesTheUnicodeReferenceOnGeneratedNames() {
        let vocabulary = ["CA", "EN", "FR", "US", "UK", "|", "||", ":", "HD", "FHD", "UHD", "4K", "8K", "HDR", "RAW", "BK", "SD",
                          "H", "D", "U", "F", "S", "60FPS", "50fps", "1080p", "(4K)", "[HD]", "HD/RAW", "+1", "4", "CBC", "NEWS",
                          "#", "##", "***", "H.264", "HEVC", "x|y", "(", "a b", "CA|", "|FR|", "240p", "12345", "  ", "\t"]
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        for _ in 0..<20_000 {
            let separator = [" ", " ", "", "  "][next(4)]
            let name = (0..<next(10)).map { _ in vocabulary[next(vocabulary.count)] }.joined(separator: separator)
            XCTAssertEqual(IPTVChannelName.cleaned(name), IPTVChannelName.cleanedUnicode(name), name.debugDescription)
        }
    }

    @MainActor
    func testSplitOver60kRealisticNamesPerformance() throws {
        try PerformanceProbe.requireEnabled()
        let names = Self.realisticNames(count: 60_000)
        measure {
            var tagged = 0
            for name in names { tagged += IPTVChannelName.split(name).tags.count }
            XCTAssertGreaterThan(tagged, 0)
        }
    }

    func testSpacedFPSAndAmpersandDescriptorsAndVIPPackagePrefix() {
        let fps = IPTVChannelName.split("VIP: SKY SPORTS GOLF 2 ᴿᴬᵂ ⁵⁰ FPS", groups: ["UK| SKY SPORTS ᶠᴴᴰ ⱽᴵᴾ ᴰᴼᴸᴮʸ"])
        XCTAssertEqual(fps.name, "SKY SPORTS GOLF 2")
        XCTAssertEqual(fps.tags, [.package("VIP"), .raw, .fps(50)])

        let amp = IPTVChannelName.split("VIP: SKY SPORTS ARENA ⁴ᵏ & ³⁸⁴⁰ᴾ", groups: ["UK| SKY SPORTS ᶠᴴᴰ ⱽᴵᴾ ᴰᴼᴸᴮʸ"])
        XCTAssertEqual(amp.name, "SKY SPORTS ARENA")
        XCTAssertEqual(amp.tags, [.package("VIP"), .k4])

        // `&` that is part of the channel name stays intact when not between feed descriptors.
        let keepAmp = IPTVChannelName.split("UK: CRIME & INVESTIGATION HD")
        XCTAssertEqual(keepAmp.name, "CRIME & INVESTIGATION")
        XCTAssertEqual(keepAmp.tags, [.country("GB"), .hd])

        let bk2 = IPTVChannelName.split("VIP: SKY SPORTS CRICKET ⁽ᴮᴷ²⁾ SD ʰᵉᵛᶜ", groups: ["UK| SPORTS SD ⱽᴵᴾ"])
        XCTAssertEqual(bk2.name, "SKY SPORTS CRICKET")
        XCTAssertEqual(bk2.tags, [.package("VIP"), .backup])
    }

    func testWebSourceNotesAreDroppedAtAnyResolution() {
        for note in ["WEB 720", "WEB 720P", "WEB 1080", "WEB 1080P", "web 1080p"] {
            let split = IPTVChannelName.split("DE: ZORB SPORT 2 ᴴᴰ (\(note))")
            XCTAssertEqual(split.name, "ZORB SPORT 2", note)
            XCTAssertEqual(split.tags, [.country("DE"), .hd], note)
        }
    }

    func testTopTenGlobalParserRules() {
        // Trailing decorative symbol `◉`, `VIP`, `LQ`, `*MULTI*`, `ULTRA RAW`, small-caps, `HD+`/`4K+`
        let fisheye = IPTVChannelName.split("SE: SVT 9 ᴴᴰ ◉")
        XCTAssertEqual(fisheye.name, "SVT 9")
        XCTAssertEqual(fisheye.tags, [.country("SE"), .hd])

        let vip = IPTVChannelName.split("SE: SVT 9 ᴴᴰ ⱽᴵᴾ")
        XCTAssertEqual(vip.name, "SVT 9")
        XCTAssertEqual(vip.tags, [.country("SE"), .hd])

        let lq = IPTVChannelName.split("NL: NPO 1 LQ")
        XCTAssertEqual(lq.name, "NPO 1")
        XCTAssertEqual(lq.tags, [.country("NL")])

        let multi = IPTVChannelName.split("DK: V Sport Golf ᴿᴬᵂ *MULTI*")
        XCTAssertEqual(multi.name, "V Sport Golf")
        XCTAssertEqual(multi.tags, [.country("DK"), .raw])

        let ultraRaw = IPTVChannelName.split("SE: KANAL 9 ᵁᴸᵀᴿᴬ ᴿᴬᵂ")
        XCTAssertEqual(ultraRaw.name, "KANAL 9")
        XCTAssertEqual(ultraRaw.tags, [.country("SE"), .raw])

        let smallCaps = IPTVChannelName.split("GOLD: EUROSPORT 4 ʜᴅ", groups: ["TR| BEIN SPORTS FHD GOLD"])
        XCTAssertEqual(smallCaps.name, "EUROSPORT 4")
        XCTAssertEqual(smallCaps.tags, [.package("GOLD"), .hd])

        let plusRes = IPTVChannelName.split("TR VIP: EUROSPORT 4 HD+", groups: ["TR| SPOR KANALLARI VIP"])
        XCTAssertEqual(plusRes.name, "EUROSPORT 4")
        XCTAssertEqual(plusRes.tags, [.country("TR"), .package("VIP"), .hd])

        let brandPlus = IPTVChannelName.split("FR: CANAL+ 4K")
        XCTAssertEqual(brandPlus.name, "CANAL+")
        XCTAssertEqual(brandPlus.tags, [.country("FR"), .k4])

        // Balanced brackets + transport/status annotations + leading combining mark
        let webSource = IPTVChannelName.split("DE: DAZN 9 ᴴᴰ (WEB 720P)")
        XCTAssertEqual(webSource.name, "DAZN 9")
        XCTAssertEqual(webSource.tags, [.country("DE"), .hd])

        let not247 = IPTVChannelName.split("IT: TELE COMO HD [NOT 24/7]")
        XCTAssertEqual(not247.name, "TELE COMO")
        XCTAssertEqual(not247.tags, [.country("IT"), .hd])

        let combining = IPTVChannelName.split("\u{0650}AL: RTV TIRANA DOKUMENTAR")
        XCTAssertEqual(combining.name, "RTV TIRANA DOKUMENTAR")
        XCTAssertEqual(combining.tags, [.country("AL")])

        // Package prefixes: GOLD:, AL-VIP:, SKYGO:, AF: in FR| CANAL+ AFRICA FHD, VO: in ES| VODAFONE
        let alVip = IPTVChannelName.split("AL-VIP: RTSH 9 ᴿᴬᵂ", groups: ["AL| ALBANIA ᶠᴴᴰ ⱽᴵᴾ"])
        XCTAssertEqual(alVip.name, "RTSH 9")
        XCTAssertEqual(alVip.tags, [.country("AL"), .package("VIP"), .raw])

        let skyGo = IPTVChannelName.split("SKYGO: DAZN 9 HD", groups: ["DE| SKY GO SPORTS ᶠᴴᴰ"])
        XCTAssertEqual(skyGo.name, "DAZN 9")
        XCTAssertEqual(skyGo.tags, [.package("SKYGO"), .hd])

        let af = IPTVChannelName.split("AF: AB1", groups: ["FR| CANAL+ AFRICA FHD"])
        XCTAssertEqual(af.name, "AB1")
        XCTAssertEqual(af.tags, [.package("AF")])

        let vo = IPTVChannelName.split("VO: LA OCTAVA ᴴᴰ", groups: ["ES| VODAFONE ᶠᴴᴰ"])
        XCTAssertEqual(vo.name, "LA OCTAVA")
        XCTAssertEqual(vo.tags, [.package("VO"), .hd])
    }

    @MainActor
    func testCleanedBaseline60k() throws {
        try PerformanceProbe.requireEnabled()
        let names = Self.realisticNames(count: 60_000)
        measure {
            var length = 0
            for name in names { length += IPTVChannelName.cleaned(name).utf8.count }
            XCTAssertGreaterThan(length, 0)
        }
    }

    static func realisticNames(count: Int) -> [String] {
        let prefixes = ["", "", "CA EN: ", "CA FR: ", "US EN: ", "CA| ", "US| ", "UK| ", "|FR| "]
        let bases = ["CBC CALGARY", "CTV NEWS", "GLOBAL TORONTO", "TSN 1", "SPORTSNET ONE", "ESPN 2", "FOX 5", "CHANNEL 4", "BBC One", "Sky Sports 10"]
        let suffixes = ["", "", "", " HD", " FHD", " 4K", " UHD", " HD 60FPS", " RAW", " (4K)", " 1080p", " +1",
                        " \u{1D34}\u{1D30}/\u{1D3F}\u{1D2C}\u{1D42} \u{2076}\u{2070}\u{1DA0}\u{1D56}\u{02E2}", " \u{1D34}\u{1D30}"]
        return (0..<count).map { index in
            prefixes[index % prefixes.count] + bases[(index / 7) % bases.count] + " \(index % 97)" + suffixes[(index / 3) % suffixes.count]
        }
    }
}
