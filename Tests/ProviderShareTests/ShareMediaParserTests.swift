import XCTest
@testable import ProviderShare

final class ShareMediaParserTests: XCTestCase {
    func testISODiscImagesArePlayableAndKeepFilenameClassification() {
        for name in ["Film (2024).iso", "Film (2024).ISO", "Film (2024).Iso"] {
            XCTAssertTrue(ShareMediaParser.isVideoFile(name))
            XCTAssertEqual(movie("Movies/\(name)")?.title, "Film")
            XCTAssertEqual(movie("Movies/\(name)")?.year, 2024)
        }
        XCTAssertEqual(episode("TV/Show/Season 1/Show.S01E02.iso")?.episode, 2)
        for name in ["Film.iso.zip", "Film.iso.nfo", "poster.jpg", "checksum.md5"] {
            XCTAssertFalse(ShareMediaParser.isVideoFile(name))
        }
        for name in ["Film.mkv", "Film.mp4", "Film.m2ts"] {
            XCTAssertTrue(ShareMediaParser.isVideoFile(name))
        }
    }

    private func classify(_ relPath: String) -> ShareMediaParser.Kind {
        ShareMediaParser.classify(relPath: relPath)
    }

    private func episode(_ relPath: String, file: StaticString = #filePath, line: UInt = #line)
        -> ShareMediaParser.Episode? {
        guard case let .episode(ep) = classify(relPath) else {
            XCTFail("expected episode for \(relPath)", file: file, line: line); return nil
        }
        return ep
    }

    private func movie(_ relPath: String, file: StaticString = #filePath, line: UInt = #line)
        -> ShareMediaParser.Movie? {
        guard case let .movie(m) = classify(relPath) else {
            XCTFail("expected movie for \(relPath)", file: file, line: line); return nil
        }
        return m
    }

    // MARK: - Bare-numbered anime/TV become episodes in a series context

    func testBareNumberedAnimeWithDashIsEpisode() {
        let ep = episode("Anime/Sword Art Online II/Sword Art Online II - 18.mkv")
        XCTAssertEqual(ep?.series, "Sword Art Online II")
        XCTAssertEqual(ep?.season, 1)
        XCTAssertEqual(ep?.episode, 18)
    }

    func testBareNumberedAnimeNoDashIsEpisode() {
        let ep = episode("Anime/Sword Art Online 2/Sword Art Online 2 18.mkv")
        XCTAssertEqual(ep?.series, "Sword Art Online 2")
        XCTAssertEqual(ep?.episode, 18)
    }

    func testBareNumberInSeasonFolderTakesSeasonFromFolder() {
        let ep = episode("TV/Show/Season 3/Show 07.mkv")
        XCTAssertEqual(ep?.series, "Show")
        XCTAssertEqual(ep?.season, 3)
        XCTAssertEqual(ep?.episode, 7)
    }

    func testEMarkerBareEpisode() {
        let ep = episode("TV Shows/Show/Show E18.mkv")
        XCTAssertEqual(ep?.episode, 18)
        XCTAssertEqual(ep?.season, 1)
    }

    func testHashMarkerBareEpisode() {
        XCTAssertEqual(episode("TV/Show/Show #18.mkv")?.episode, 18)
    }

    func testBracketedBareEpisode() {
        let ep = episode("Anime/Show/Show [18].mkv")
        XCTAssertEqual(ep?.series, "Show")
        XCTAssertEqual(ep?.episode, 18)
    }

    func testSpecialsFolderIsSeasonZero() {
        let ep = episode("TV/Show/Specials/Show 02.mkv")
        XCTAssertEqual(ep?.season, 0)
        XCTAssertEqual(ep?.episode, 2)
    }

    func testStaffelFolderIsSeason() {
        let ep = episode("TV/Show/Staffel 2/Show 03.mkv")
        XCTAssertEqual(ep?.season, 2)
        XCTAssertEqual(ep?.episode, 3)
    }

    func testExplicitMarkerStillWinsInSeasonFolder() {
        let ep = episode("TV Shows/Breaking Bad/Season 02/Breaking Bad - S02E05.mkv")
        XCTAssertEqual(ep?.season, 2)
        XCTAssertEqual(ep?.episode, 5)
    }

    func testExplicitMarkerWorksWithoutFolderContext() {
        XCTAssertNotNil(episode("Downloads/Breaking Bad S01E01.mkv"))
    }

    func testCompactEpisodeMarkersAndNumberFirstSeasonFiles() {
        for path in [
            "Harbor SE2.EP03 - Platform 9.mkv",
            "TV Shows/Harbor/Batch/02.03 Platform 9.mkv",
            "TV Shows/Harbor/Season 02/2-03 Platform 9.mkv",
            "Harbor/Season 02/03 Platform 9.mkv",
            "Harbor/Season 02/Episode 03 - Platform 9.mkv",
        ] {
            let ep = episode(path)
            XCTAssertEqual(ep?.series, "Harbor", path)
            XCTAssertEqual(ep?.season, 2, path)
            XCTAssertEqual(ep?.episode, 3, path)
            XCTAssertEqual(ep?.title, "Platform 9", path)
        }
        XCTAssertEqual(episode("TV/30 Rock (2006)/Season 2/30 Rock - 08.mkv")?.episode, 8)
        XCTAssertNotNil(movie("Movies/Base2.ep03.mkv"))
        XCTAssertNotNil(movie("Movies/02.03 Platform 9.mkv"))
    }

    // MARK: - Series anchored to the show folder (not filename/nested folders)

    func testShowFolderOverridesFilenameVariantPrefix() {
        let ep = episode(
            "TV Shows/Arrested Development/Season 4/Arrested.Development.Remix.S04E01.The.Fall.1080p.mkv"
        )
        XCTAssertEqual(ep?.series, "Arrested Development")
        XCTAssertEqual(ep?.season, 4)
        XCTAssertEqual(ep?.episode, 1)
    }

    func testShowFolderOverridesRedundantNestedSubfolder() {
        let ep = episode(
            "TV Shows/Arrested Development/Season 1/Arrested Development S01/S01E01 - Pilot.mkv"
        )
        XCTAssertEqual(ep?.series, "Arrested Development")
        XCTAssertEqual(ep?.season, 1)
        XCTAssertEqual(ep?.episode, 1)
    }

    func testVariantPrefixAndCleanNameGroupToSameSeriesKey() {
        let remix = episode(
            "TV Shows/Arrested Development/Season 4/Arrested.Development.Remix.S04E01.x.mkv"
        )
        let plain = episode(
            "TV Shows/Arrested Development/Season 1/S01E09 - Storming the Castle.mkv"
        )
        XCTAssertEqual(
            ShareCatalogID.seriesKey(fromTitle: remix?.series ?? ""),
            ShareCatalogID.seriesKey(fromTitle: plain?.series ?? "")
        )
    }

    func testShowFolderAnchorHopsStackedSeasonFolders() {
        let ep = episode("TV/Better Call Saul/Season 3/Better.Call.Saul.S03E05.mkv")
        XCTAssertEqual(ep?.series, "Better Call Saul")
    }

    func testLooseFileKeepsFilenameSeriesWithoutShowFolder() {
        let ep = episode("Downloads/Breaking Bad S01E01.mkv")
        XCTAssertEqual(ep?.series, "Breaking Bad")
    }

    func testBareNumberStripsResolutionBeforePickingEpisode() {
        let ep = episode("Anime/Show/Show - 09 [1080p].mkv")
        XCTAssertEqual(ep?.episode, 9)
    }

    // MARK: - Movie guards (trailing numbers must NOT read as episodes)

    func testMovieWithTrailingNumberInMoviesFolderStaysMovie() {
        let m = movie("Movies/Rocky 2 (2006).mkv")
        XCTAssertEqual(m?.title, "Rocky 2")
        XCTAssertEqual(m?.year, 2006)
    }

    func testOceansElevenStaysMovie() {
        XCTAssertEqual(movie("Movies/Ocean's 11 (2001).mkv")?.year, 2001)
    }

    func testBladeRunner2049UsesReleaseYearNotTitleNumber() {
        let m = movie("Movies/Blade Runner 2049 (2017).mkv")
        XCTAssertEqual(m?.title, "Blade Runner 2049")
        XCTAssertEqual(m?.year, 2017)
    }

    func testMovieInDedicatedFolderVersion() {
        let m = movie("Movies/Star Wars (1977)/Star Wars (1977) Bluray-1080p.mkv")
        XCTAssertEqual(m?.title, "Star Wars")
        XCTAssertEqual(m?.year, 1977)
    }

    func testMovieProviderTagIsNotAReleaseYearOrPartOfTheGroupTitle() {
        for tag in ["{tmdb-1998}", "[TMDBid-1998]"] {
            let folder = "North Shore (1987) \(tag)"
            let path = "Movies/\(folder)/\(folder) - 1080p.mkv"
            let m = movie(path)
            XCTAssertEqual(m?.title, "North Shore")
            XCTAssertEqual(m?.year, 1987)
            let group = ShareMediaParser.movieGrouping(relPath: path, parsedTitle: "Version", parsedYear: nil)
            XCTAssertEqual(group.title, "North Shore")
            XCTAssertEqual(group.year, 1987)
            XCTAssertEqual(ShareMediaParser.embeddedProviderIDs(relPath: path), ["tmdb": "1998"])
            XCTAssertNil(movie("Movies/North Shore \(tag).mkv")?.year)
        }
        XCTAssertEqual(movie("Movies/1917.mkv"), .init(title: "1917", year: nil))
        XCTAssertEqual(movie("Movies/1917 (2019).mkv"), .init(title: "1917", year: 2019))
    }

    func testStackedMoviePartsRequireSeparateTokens() {
        XCTAssertEqual(ShareMediaParser.stackedPartToken(fileName: "Film.Disc 02.mkv"), "disc2")
        XCTAssertEqual(ShareMediaParser.stackedPartToken(fileName: "Film.PT03.mkv"), "pt3")
        XCTAssertNil(ShareMediaParser.stackedPartToken(fileName: "Film.Counterpart2.mkv"))
        XCTAssertNil(ShareMediaParser.stackedPartToken(fileName: "Film.Part123.mkv"))
    }

    func testYearOnlyFolderDoesNotBecomeMovieIdentity() {
        let grouping = ShareMediaParser.movieGrouping(
            relPath: "Movies/2024/Actual Movie (2019).mkv",
            parsedTitle: "Actual Movie",
            parsedYear: 2019
        )
        XCTAssertEqual(grouping.title, "Actual Movie")
        XCTAssertEqual(grouping.year, 2019)
    }

    func testAnimeMovieIsMovieNotEpisode() {
        let m = movie("Anime Movies/Your Name (2016).mkv")
        XCTAssertEqual(m?.title, "Your Name")
        XCTAssertEqual(m?.year, 2016)
    }

    func testNumberedAnimeFilmInsideMixedAnimeRootIsMovie() {
        let ghost = movie("Anime/Ghost in the Shell 2 (2004)/Ghost in the Shell 2 (2004).mkv")
        XCTAssertEqual(ghost?.title, "Ghost in the Shell 2")
        XCTAssertEqual(ghost?.year, 2004)

        let bladeRunner = movie("Anime/Blade Runner 2049 (2017)/Blade Runner 2049 (2017).mkv")
        XCTAssertEqual(bladeRunner?.title, "Blade Runner 2049")
        XCTAssertEqual(bladeRunner?.year, 2017)
    }

    func testNumberedFilmDirectlyInsideSeriesRootIsMovie() {
        let bladeRunner = movie("Anime/Blade Runner 2049 (2017).mkv")
        XCTAssertEqual(bladeRunner?.title, "Blade Runner 2049")
        XCTAssertEqual(bladeRunner?.year, 2017)

        let oceans = movie("TV/Ocean's 13 (2007).mkv")
        XCTAssertEqual(oceans?.title, "Ocean's 13")
        XCTAssertEqual(oceans?.year, 2007)
    }

    func testYearBearingSeriesFolderStillAcceptsBareEpisodeNumber() {
        let ep = episode("TV/Show (2024)/Show 01.mkv")
        XCTAssertEqual(ep?.series, "Show")
        XCTAssertEqual(ep?.season, 1)
        XCTAssertEqual(ep?.episode, 1)
    }

    func testYearBearingSeriesFilenameStillAcceptsNewTrailingEpisodeNumber() {
        let ep = episode("TV/Show (2024)/Show (2024) 01.mkv")
        XCTAssertEqual(ep?.series, "Show")
        XCTAssertEqual(ep?.episode, 1)
    }

    func testNumericSeriesTitleStillAcceptsBareEpisodeNumber() {
        let ep = episode("TV/1923/1923 - 05.mkv")
        XCTAssertEqual(ep?.series, "1923")
        XCTAssertEqual(ep?.season, 1)
        XCTAssertEqual(ep?.episode, 5)
    }

    // MARK: - No TV context ⇒ conservative (bare numbers stay movies)

    func testBareNumberWithoutSeriesContextStaysMovie() {
        guard case .movie = classify("Downloads/Show 05.mkv") else {
            return XCTFail("expected movie without a series folder context")
        }
    }

    // MARK: - Context + season helpers

    func testLibraryContext() {
        XCTAssertEqual(ShareMediaParser.libraryContext(["Movies"]), .movieLibrary)
        XCTAssertEqual(ShareMediaParser.libraryContext(["Anime Movies"]), .movieLibrary)
        XCTAssertEqual(ShareMediaParser.libraryContext(["Anime"]), .seriesLibrary)
        XCTAssertEqual(ShareMediaParser.libraryContext(["TV Shows"]), .seriesLibrary)
        XCTAssertEqual(ShareMediaParser.libraryContext(["Downloads"]), .unknown)
    }

    func testSeasonNumberFromFolder() {
        XCTAssertEqual(ShareMediaParser.seasonNumber(fromFolder: "Season 03"), 3)
        XCTAssertEqual(ShareMediaParser.seasonNumber(fromFolder: "S3"), 3)
        XCTAssertEqual(ShareMediaParser.seasonNumber(fromFolder: "Staffel 2"), 2)
        XCTAssertEqual(ShareMediaParser.seasonNumber(fromFolder: " Series 003 "), 3)
        XCTAssertEqual(ShareMediaParser.seasonNumber(fromFolder: "S0003"), 3)
        XCTAssertNil(ShareMediaParser.seasonNumber(fromFolder: "S 3"))
        XCTAssertNil(ShareMediaParser.seasonNumber(fromFolder: "Season 2 Extended"))
        XCTAssertEqual(ShareMediaParser.seasonNumber(fromFolder: "Specials"), 0)
        XCTAssertNil(ShareMediaParser.seasonNumber(fromFolder: "Anime"))
        XCTAssertNil(ShareMediaParser.seasonNumber(fromFolder: "Series"))
    }

    // MARK: - Real-library series-title normalization (junky folder → clean title)

    private func seriesKey(_ title: String) -> String {
        ShareCatalogID.seriesKey(fromTitle: title)
    }

    func testJunkFolderTokensAreStrippedFromSeriesTitle() {
        XCTAssertEqual(episode("TV/Deadloch.cc/Deadloch.S01E01.mkv")?.series, "Deadloch")
        XCTAssertEqual(episode("TV/Sharp Objects cc/Sharp.Objects.S01E01.mkv")?.series, "Sharp Objects")
        XCTAssertEqual(episode("TV/Yellowjackets cc/Yellowjackets.S02E01.mkv")?.series, "Yellowjackets")
        XCTAssertEqual(episode("TV/Barry Season 02/Barry.S02E01.mkv")?.series, "Barry")
    }

    func testLastOfUsJunkyFolderNormalizes() {
        let ep = episode("TV/The Last of Us Season 01 LVL7T7/The.Last.of.Us.S01E01.mkv")
        XCTAssertEqual(ep?.series, "The Last of Us")
        let withYear = episode("TV/The Last of Us/The.Last.of.Us.2023.S01E01.mkv")
        XCTAssertEqual(withYear?.series, "The Last of Us")
        XCTAssertEqual(withYear?.year, 2023)
    }

    func testHouseOfTheDragonSplitFoldersMergeToOneSeries() {
        let plain = episode("TV/House of the Dragon/House.of.the.Dragon.S01E01.mkv")
        let junky = episode(
            "TV/House of the Dragon (2022) Season 1 S01 (1080p BluRay x265)/House.of.the.Dragon.S01E02.mkv"
        )
        XCTAssertEqual(plain?.series, "House of the Dragon")
        XCTAssertEqual(junky?.series, "House of the Dragon")
        XCTAssertEqual(seriesKey(plain?.series ?? "a"), seriesKey(junky?.series ?? "b"))
    }

    func testAvatarAnimatedAndLiveActionStaySeparateSeries() {
        let animated = episode("TV/Avatar the Last Airbender/Avatar.the.Last.Airbender.S01E01.mkv")
        let liveAction = episode("TV/Avatar (2024)/Avatar.The.Last.Airbender.2024.S01E01.mkv")
        XCTAssertEqual(liveAction?.series, "Avatar")
        XCTAssertEqual(liveAction?.year, 2024)
        XCTAssertNotEqual(
            seriesKey(animated?.series ?? "a"),
            seriesKey(liveAction?.series ?? "b")
        )
    }

    func testGenericFolderRecoversRicherFilenameTitleAsSearchAlternate() {
        XCTAssertEqual(
            ShareMediaParser.filenameSeriesTitle(
                relPath: "TV/Avatar (2024)/Avatar.The.Last.Airbender.2024.S01E01.mkv"
            ),
            "Avatar The Last Airbender"
        )
        XCTAssertEqual(
            ShareMediaParser.filenameSeriesTitle(relPath: "TV/Barry Season 02/Barry.S02E01.mkv"),
            "Barry"
        )
    }

    func testNumericAndShortTitlesSurviveNormalization() {
        XCTAssertEqual(episode("TV/1883/1883.S01E01.mkv")?.series, "1883")
        XCTAssertEqual(episode("TV/1923/1923.S01E02.mkv")?.series, "1923")
        XCTAssertEqual(episode("TV/Max Headroom/Max.Headroom.S01E01.mkv")?.series, "Max Headroom")
    }

    func testReleaseTagIsNotMistakenForEpisodeTitle() {
        XCTAssertNil(episode("TV/Show/Show.S01E01.HDR.mkv")?.title)
        XCTAssertNil(episode("TV/Show/Show.S01E02.2160p.DV.mkv")?.title)
        XCTAssertEqual(episode("TV/Show/Show.S01E03.The Reveal.mkv")?.title, "The Reveal")
    }

    // MARK: - Robust series keys (same show under inconsistent folder names merges)

    func testLeadingArticleFoldedInSeriesKey() {
        XCTAssertEqual(seriesKey("The Mandalorian"), seriesKey("mandalorian"))
        XCTAssertEqual(seriesKey("mandalorian"), "mandalorian")
        XCTAssertEqual(seriesKey("House of the Dragon"), "house-of-the-dragon")
        XCTAssertEqual(seriesKey("The"), "the")
    }

    func testPossessiveApostropheFoldedInSeriesKey() {
        XCTAssertEqual(seriesKey("The Handmaid's Tale"), seriesKey("The Handmaids Tale"))
        XCTAssertEqual(seriesKey("The Handmaid's Tale"), "handmaids-tale")
    }

    func testDifferentTitlesStillGetDifferentKeys() {
        XCTAssertNotEqual(seriesKey("Avatar"), seriesKey("Avatar The Last Airbender"))
    }

    // MARK: - Embedded provider ids split a same-named different show

    func testEmbeddedProviderTagExtraction() {
        XCTAssertEqual(
            ShareMediaParser.embeddedProviderTag(relPath: "TV/One Piece (1999) [tvdb-81797]/One Piece - 009.mkv"),
            "tvdb-81797"
        )
        XCTAssertEqual(
            ShareMediaParser.embeddedProviderTag(relPath: "TV/Show {tmdb-1399}/Show.S01E01.mkv"),
            "tmdb-1399"
        )
        XCTAssertEqual(
            ShareMediaParser.embeddedProviderTag(relPath: "TV/Show [imdb-tt0944947]/Show.S01E01.mkv"),
            "imdb-tt0944947"
        )
        XCTAssertNil(ShareMediaParser.embeddedProviderTag(relPath: "TV/Plain Show/Plain.Show.S01E01.mkv"))
    }

    func testEmbeddedProviderIDsReturnsEveryNamespacePresent() {
        let ids = ShareMediaParser.embeddedProviderIDs(
            relPath: "TV/Show [tvdb-81797] {tmdb-1399} [imdb-tt0944947]/Show.S01E01.mkv"
        )
        XCTAssertEqual(ids["tvdb"], "81797")
        XCTAssertEqual(ids["tmdb"], "1399")
        XCTAssertEqual(ids["imdb"], "tt0944947")
    }

    func testEmbeddedProviderIDsEmptyForPlainPath() {
        XCTAssertTrue(ShareMediaParser.embeddedProviderIDs(relPath: "TV/Plain Show/Plain.Show.S01E01.mkv").isEmpty)
    }

    func testConflictingFolderAndFilenameIDsRemainExplicitlyAmbiguous() {
        let relPath = "TV/Show [tvdb-100]/Show.S01E01 [tvdb-200].mkv"
        let ids = ShareMediaParser.embeddedProviderIDs(relPath: relPath)
        XCTAssertEqual(ids["tvdb"], ShareMediaParser.conflictingExplicitIDMarker)
        XCTAssertNil(ShareMediaParser.embeddedProviderTag(relPath: relPath))
    }

    func testEmbeddedProviderTagStillPicksStrongestFromFullDict() {
        let relPath = "TV/Show [tvdb-81797] [imdb-tt0944947]/Show.S01E01.mkv"
        XCTAssertEqual(ShareMediaParser.embeddedProviderTag(relPath: relPath), "tvdb-81797")
    }

    // MARK: - Explicit id normalization (shared by filename + NFO ids)

    func testCanonicalExplicitIDNormalizesIMDb() {
        let result = ShareMediaParser.canonicalExplicitID(namespace: "IMDb", value: "TT1234567")
        XCTAssertEqual(result?.namespace, "imdb")
        XCTAssertEqual(result?.value, "tt1234567")
    }

    func testCanonicalExplicitIDRejectsMalformedIMDb() {
        XCTAssertNil(ShareMediaParser.canonicalExplicitID(namespace: "imdb", value: "1234567"))
        XCTAssertNil(ShareMediaParser.canonicalExplicitID(namespace: "imdb", value: "tt"))
    }

    func testCanonicalExplicitIDRejectsNonPositiveNumericValues() {
        XCTAssertNil(ShareMediaParser.canonicalExplicitID(namespace: "tmdb", value: "-5"))
        XCTAssertNil(ShareMediaParser.canonicalExplicitID(namespace: "tvdb", value: "0"))
        XCTAssertNil(ShareMediaParser.canonicalExplicitID(namespace: "tvdb", value: "1.5"))
        XCTAssertNil(ShareMediaParser.canonicalExplicitID(namespace: "anilist", value: "  "))
    }

    func testCanonicalExplicitIDFoldsAliases() {
        XCTAssertEqual(ShareMediaParser.canonicalExplicitID(namespace: "thetvdb", value: "81797")?.namespace, "tvdb")
        XCTAssertEqual(ShareMediaParser.canonicalExplicitID(namespace: "myanimelist", value: "42")?.namespace, "mal")
        XCTAssertEqual(ShareMediaParser.canonicalExplicitID(namespace: "themoviedb", value: "42")?.namespace, "tmdb")
    }

    func testCanonicalExplicitIDPreservesForwardCompatibleNamespace() {
        let result = ShareMediaParser.canonicalExplicitID(namespace: "letterboxd", value: "some-slug")
        XCTAssertEqual(result?.namespace, "letterboxd")
        XCTAssertEqual(result?.value, "some-slug")
    }

    func testCanonicalExplicitIDRejectsBlankValue() {
        XCTAssertNil(ShareMediaParser.canonicalExplicitID(namespace: "letterboxd", value: "   "))
    }

    func testOnePieceAnimeAndLiveActionSplitByEmbeddedTvdbId() {
        let anime = episode("Anime/One Piece (1999) [tvdb-81797]/One Piece - 009 - The Liar.mkv")
        let live = episode("TV/One Piece (2023)/One.Piece.2023.S01E01.mkv")
        XCTAssertEqual(anime?.series, "One Piece")
        XCTAssertEqual(anime?.providerTag, "tvdb-81797")
        XCTAssertNil(live?.providerTag)
        XCTAssertNotEqual(
            ShareCatalogID.seriesKey(fromTitle: anime?.series ?? "a", providerTag: anime?.providerTag),
            ShareCatalogID.seriesKey(fromTitle: live?.series ?? "b", providerTag: live?.providerTag)
        )
    }

    func testProviderTagKeyMatchesPlainKeyWhenAbsent() {
        XCTAssertEqual(
            ShareCatalogID.seriesKey(fromTitle: "Breaking Bad", providerTag: nil),
            ShareCatalogID.seriesKey(fromTitle: "Breaking Bad")
        )
    }

    // MARK: - Conservative stop tokens (real title words are never truncated)

    func testAmbiguousWordsDoNotTruncateTitles() {
        XCTAssertEqual(episode("TV/The Collection/The.Collection.S01E01.mkv")?.series, "The Collection")
        XCTAssertEqual(episode("TV/Mad Max/Mad.Max.S01E01.mkv")?.series, "Mad Max")
        XCTAssertEqual(episode("TV/The Complete Works/The.Complete.Works.S01E01.mkv")?.series, "The Complete Works")
    }

    func testTechnicalTagsStillTruncate() {
        XCTAssertEqual(episode("TV/Deadloch.cc/Deadloch.S01E01.mkv")?.series, "Deadloch")
        XCTAssertEqual(episode("TV/Show BluRay x265/Show.S01E01.mkv")?.series, "Show")
    }

    // MARK: - Embedded provider-id digits are not misread as the year

    func testProviderTagDigitsNotParsedAsYear() {
        XCTAssertEqual(ShareMediaParser.extractYear("Show (1990) [tmdb-2019]"), 1990)
        XCTAssertEqual(ShareMediaParser.extractYear("Show (1990) (tmdb-2019)"), 1990)
        XCTAssertEqual(ShareMediaParser.extractYear("One Piece (1999) [tvdb-81797]"), 1999)
        let ep = episode("TV/Show (1990) [tmdb-2019]/Show.S01E01.mkv")
        XCTAssertEqual(ep?.year, 1990)
        XCTAssertEqual(ep?.providerTag, "tmdb-2019")
    }

    // MARK: - Release year AFTER the episode marker

    func testYearAfterMarkerIsCapturedAsSeriesYear() {
        let ep = episode("TV Shows/The Eternaut/Season 1/The Eternaut S01E01 2025 2160p NF WEB-DL HDR H 265.mkv")
        XCTAssertEqual(ep?.series, "The Eternaut")
        XCTAssertEqual(ep?.year, 2025)
        XCTAssertNil(ep?.title, "a release string starting with a year is not an episode title")
    }

    func testYearBeforeMarkerStillPreferred() {
        let ep = episode("TV/Show (2019)/Show.2019.S01E01.The Pilot.mkv")
        XCTAssertEqual(ep?.year, 2019)
        XCTAssertEqual(ep?.title, "The Pilot")
    }

    func testNamesakeIdentityUsesTheSeriesNameNotTheEpisodeAirYear() {
        XCTAssertEqual(episode("Dark Matter (2024)/Dark Matter S01E01.mkv")?.identityYear, 2024)
        XCTAssertEqual(episode("TV/Scrubs.2026.S01E01.mkv")?.identityYear, 2026)
        XCTAssertEqual(episode("TV/Scrubs (2001)/Season 9/Scrubs.S09E01.2009.mkv")?.year, 2001)
        XCTAssertNil(episode("TV/Scrubs/Season 9/Scrubs.S09E01.2009.mkv")?.identityYear)
        XCTAssertNil(episode("Downloads (2025)/Dark Matter S01E01.mkv")?.identityYear)
        XCTAssertNil(episode("TV/1923/1923.S01E01.mkv")?.year)
        XCTAssertNil(episode("TV/News/News.2024.02.07.S01E01.mkv")?.identityYear)
    }

    func testRealEpisodeTitleAfterMarkerStillKept() {
        let ep = episode("TV/Show/Show.S01E03.The Reveal.1080p.mkv")
        XCTAssertEqual(ep?.title, "The Reveal")
    }

    // MARK: - Nested sub-show folders (spinoff under a parent show folder)

    func testNestedSubShowFolderUsesSpecificFilenameTitle() {
        let ep = episode(
            "TV Shows/The Witcher/Blood Origin/The.Witcher.Blood.Origin.S01E01.Of.Ballads.1080p.mkv"
        )
        XCTAssertEqual(ep?.series, "The Witcher Blood Origin")
        XCTAssertEqual(ep?.season, 1)
        XCTAssertEqual(ep?.episode, 1)
    }

    func testNestedSubShowMergesWithSiblingSpinoffFolder() {
        let nested = episode(
            "TV Shows/The Witcher/Blood Origin/The.Witcher.Blood.Origin.S01E01.x.mkv"
        )
        let sibling = episode(
            "TV Shows/The Witcher Blood Origin/Season 1/The.Witcher.Blood.Origin.S01E01.x.mkv"
        )
        XCTAssertEqual(
            ShareCatalogID.seriesKey(fromTitle: nested?.series ?? "a"),
            ShareCatalogID.seriesKey(fromTitle: sibling?.series ?? "b")
        )
    }

    func testParentShowNotAffectedByNestedSpinoff() {
        let ep = episode("TV Shows/The Witcher/Season 1/The.Witcher.S01E01.HDR.mkv")
        XCTAssertEqual(ep?.series, "The Witcher")
        XCTAssertNotEqual(
            ShareCatalogID.seriesKey(fromTitle: ep?.series ?? "a"),
            ShareCatalogID.seriesKey(fromTitle: "The Witcher Blood Origin")
        )
    }

    func testNestedFolderDoesNotOverrideOrdinaryVariantPrefix() {
        let ep = episode(
            "TV Shows/Arrested Development/Season 4/Arrested.Development.Remix.S04E01.mkv"
        )
        XCTAssertEqual(ep?.series, "Arrested Development")
    }

    func testDateEpisodeInYearSubfolderFoldsIntoShow() {
        let ep = episode(
            "TV Shows/American Pickers/2022/American Pickers 2022/American Pickers - S2022E01 - Skateboards.mkv"
        )
        XCTAssertEqual(
            ShareCatalogID.seriesKey(fromTitle: ep?.series ?? "x"),
            "american-pickers"
        )
    }

    func testNestedShortInitialsSuffixFoldsIntoShow() {
        let ep = episode(
            "TV Shows/Love on the Spectrum/Season 3/Love.on.the.Spectrum.U.S.S03E01.1080p/Love.on.the.Spectrum.U.S.S03E01.1080p.mkv"
        )
        XCTAssertEqual(
            ShareCatalogID.seriesKey(fromTitle: ep?.series ?? "x"),
            "love-on-the-spectrum"
        )
    }

    func testStrayVariantFilenameUnderSeasonFolderFoldsIntoShow() {
        let normal = episode(
            "TV Shows/Your Honor/Season 1/Your Honor (2020) Season 01 S01 (2160p)/Your Honor S01E01 Part One.mkv"
        )
        let stray = episode(
            "TV Shows/Your Honor/Season 1/Your Honor (2020) Season 01 S01 (2160p)/Your Honor US.S01E10 Part Ten.mkv"
        )
        XCTAssertEqual(normal?.series, "Your Honor")
        XCTAssertEqual(
            ShareCatalogID.seriesKey(fromTitle: normal?.series ?? "a"),
            ShareCatalogID.seriesKey(fromTitle: stray?.series ?? "b")
        )
    }

    func testGenuineSpinoffDirectlyUnderShowStillSplits() {
        let ep = episode(
            "TV Shows/The Witcher/Blood Origin/The.Witcher.Blood.Origin.S01E01.mkv"
        )
        XCTAssertEqual(ep?.series, "The Witcher Blood Origin")
    }

    func testSpacedTitleWithBracketedReleaseTagIsAnEpisode() {
        let rel = "TV Shows/Cobra Kai/Season 1/Cobra Kai S01E01 Ace Degenerate  [2160p NV 10bit Joy].mkv"
        let ep = episode(rel)
        XCTAssertEqual(ep?.series, "Cobra Kai")
        XCTAssertEqual(ep?.season, 1)
        XCTAssertEqual(ep?.episode, 1)
        XCTAssertEqual(ep?.title, "Ace Degenerate", "the release tag is not the episode title")
        XCTAssertEqual(ShareCatalogID.seriesKey(fromTitle: ep?.series ?? ""), "cobra-kai")
        XCTAssertFalse(
            ShareScanner.isAnimePath(rel),
            "a live-action show under TV Shows must not be routed to the Anime library"
        )
    }
}
