import XCTest
@testable import CoreModels

final class SubtitleSelectionTests: XCTestCase {
    func testRenewedSidecarDoesNotFollowAReassignedStreamPath() {
        let saved = MediaTrack(id: 4, kind: .subtitle, displayTitle: "English", sourceTitle: "Signs", language: "eng",
                               deliverySource: .localFile(URL(fileURLWithPath: "/subtitles/4.srt")), isExternal: true)
        var other = saved
        other.sourceTitle = "Full"
        var renewed = saved
        renewed.id = 9
        renewed.deliverySource = .localFile(URL(fileURLWithPath: "/subtitles/9.srt"))
        XCTAssertEqual(saved.matchingDeliveredSubtitle(in: [other, renewed]), renewed)
        XCTAssertNil(saved.matchingDeliveredSubtitle(in: [other]))
    }

    func testCallersWithoutSDHPreferencePreserveExistingStreamOrder() {
        let sdh = MediaTrack(id: 1, kind: .subtitle, displayTitle: "English SDH", language: "en")
        let regular = MediaTrack(id: 2, kind: .subtitle, displayTitle: "English", language: "en")
        XCTAssertEqual([sdh, regular].defaultSubtitleSelection(mode: .all, preferredLanguage: "en")?.id, 1)
        XCTAssertEqual([regular, sdh].defaultSubtitleSelection(mode: .all, preferredLanguage: "en")?.id, 2)
    }

    func testSDHSelectionHonorsLanguageFullDialogueAndStrictness() {
        let regular = SubtitleCandidate(id: 1, languageCode: "eng")
        let sdh = SubtitleCandidate(id: 2, languageCode: "en", isHearingImpaired: true)
        let foreign = SubtitleCandidate(id: 3, languageCode: "fr", isHearingImpaired: true)
        let forced = SubtitleCandidate(id: 4, languageCode: "en", isForced: true, isHearingImpaired: true)
        func decide(_ tracks: [SubtitleCandidate], _ preference: HearingImpairedPreference, mode: SubtitleMode = .all) -> SubtitleDecision {
            SubtitleSelector.decide(
                candidates: tracks, mode: mode, preferredLanguage: "en",
                hearingImpairedPreference: preference
            )
        }
        XCTAssertEqual(decide([regular, sdh], .preferSDH), .select(id: 2))
        XCTAssertEqual(decide([sdh, regular], .preferNonSDH), .select(id: 1))
        XCTAssertEqual(decide([foreign, regular], .preferSDH), .select(id: 1))
        XCTAssertEqual(decide([regular], .onlySDH), .none)
        XCTAssertEqual(decide([sdh], .onlyNonSDH), .none)
        XCTAssertEqual(decide([sdh], .preferNonSDH), .select(id: 2))
        XCTAssertEqual(decide([regular, forced], .preferSDH), .select(id: 1))
        XCTAssertEqual(decide([regular, sdh, forced], .onlySDH, mode: .forcedOnly), .select(id: 4))
        XCTAssertEqual(decide([regular, sdh], .preferSDH, mode: .off), .none)
        XCTAssertEqual(decide([regular, foreign], .onlySDH), .none)
        XCTAssertEqual(decide([sdh, .init(id: 5, languageCode: "en", isHearingImpaired: true)], .preferSDH), .select(id: 2))
    }

    func testSDHTitlesExternalFilesAndStreamingSelectionUseTheSamePolicy() {
        let regular = MediaTrack(id: 1, kind: .subtitle, displayTitle: "English", language: "en")
        let sdh = MediaTrack(id: 2, kind: .subtitle, displayTitle: "English [SDH]", language: "eng", isExternal: true)
        let tracks = [regular, sdh]
        XCTAssertEqual(tracks.defaultSubtitleSelection(mode: .all, preferredLanguage: "en", hearingImpairedPreference: .preferSDH)?.id, 2)
        XCTAssertFalse([regular].hasSuitableSubtitle(forLanguage: "en", hearingImpairedPreference: .onlySDH))
        XCTAssertTrue(tracks.hasSuitableSubtitle(forLanguage: "en", hearingImpairedPreference: .onlySDH))
        XCTAssertFalse(tracks.hasSuitableSubtitle(forLanguage: "en", mode: .forcedOnly, hearingImpairedPreference: .onlySDH))
        var options = StreamingPlaybackOptions(quality: .hd720)
        options.subtitleMode = .all
        options.subtitleLanguage = "en"
        options.hearingImpairedPreference = .onlySDH
        XCTAssertEqual(options.selectedSubtitle(in: tracks)?.id, 2)
        XCTAssertNil(options.selectedSubtitle(in: [regular]))
        options.subtitleTrack = regular
        XCTAssertEqual(options.selectedSubtitle(in: tracks)?.id, 1, "A manual selection overrides SDH policy")
        options.subtitlesOff = true
        XCTAssertNil(options.selectedSubtitle(in: tracks))
    }

    func testSDHDetectionDoesNotMistakeLanguageOrSubstringsForAccessibility() {
        for title in ["English [SDH]", "English CC", "Hard-of-hearing", "hearing-impaired", "English HOH"] {
            XCTAssertTrue(TrackLabeling.isHearingImpaired(title), title)
        }
        for title in ["Hindi", "hi", "Ghibli", "SDHnotATag", "English"] {
            XCTAssertFalse(TrackLabeling.isHearingImpaired(title), title)
        }
    }

    private func sub(_ id: Int, _ lang: String?, forced: Bool = false, isDefault: Bool = false) -> SubtitleCandidate {
        SubtitleCandidate(id: id, languageCode: lang, isForced: forced, isDefault: isDefault)
    }

    func testNoCandidatesIsNone() {
        XCTAssertEqual(SubtitleSelector.decide(candidates: [], mode: .all, preferredLanguage: "en"), .none)
    }

    func testRemoteMatchScoreIsRankedWithoutInventingRatingOrHashEvidence() {
        let popular = RemoteSubtitle(id: "popular", name: "Popular", language: "en",
                                     downloadCount: 1000, matchScore: 80)
        let closer = RemoteSubtitle(id: "closer", name: "Closer", language: "en",
                                    downloadCount: 10, matchScore: 95)
        let accessible = RemoteSubtitle(id: "accessible", name: "SDH", language: "en",
                                        isHearingImpaired: true, matchScore: 60)
        let candidates = [popular, closer, accessible]
        XCTAssertEqual(candidates.applying(.default).first?.id, "closer")
        XCTAssertEqual(candidates.applying(.init(hearingImpaired: .preferSDH)).first?.id, "accessible")
        XCTAssertNil(closer.communityRating)
        XCTAssertFalse(closer.isHashMatch)
    }

    func testOffNeverSelectsEvenWithMatches() {
        // Off must win over any candidate, including a forced or default track in
        // the preferred language.
        let candidates = [sub(0, "en"), sub(1, "en", forced: true), sub(2, "en", isDefault: true)]
        XCTAssertEqual(SubtitleSelector.decide(candidates: candidates, mode: .off, preferredLanguage: "en"), .none)
    }

    func testForcedOnlyPrefersForcedInPreferredLanguage() {
        let candidates = [sub(0, "en"), sub(1, "fr", forced: true), sub(2, "en", forced: true)]
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .forcedOnly, preferredLanguage: "en"),
            .select(id: 2)
        )
    }

    func testForcedOnlyDoesNotSelectEnglishWhenFrenchForcedIsMissing() {
        let candidates = [sub(0, "fra"), sub(1, "eng", forced: true)]
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .forcedOnly, preferredLanguage: "fr-CA"),
            .none
        )
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .forcedOnly, preferredLanguage: nil),
            .select(id: 1)
        )
    }

    func testForcedOnlyWithNoForcedIsNone() {
        let candidates = [sub(0, "en"), sub(1, "fr")]
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .forcedOnly, preferredLanguage: "en"),
            .none
        )
    }

    func testAllPrefersFullSubtitleInLanguageOverForced() {
        let candidates = [sub(0, "en", forced: true), sub(1, "en")]
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .all, preferredLanguage: "en"),
            .select(id: 1)
        )
    }

    func testAllMatchesThreeLetterLanguageCode() {
        let candidates = [sub(0, "fra"), sub(1, "eng")]
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .all, preferredLanguage: "en"),
            .select(id: 1)
        )
    }

    func testAllDoesNotSelectTaggedForeignDefaultWhenNoLanguageMatch() {
        // A tagged foreign-language default (German) must NOT be auto-enabled for
        // an English preference — picking a language the viewer didn't ask for is
        // the bug. Leave subtitles off.
        let candidates = [sub(0, "fr"), sub(1, "de", isDefault: true)]
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .all, preferredLanguage: "en"),
            .none
        )
    }

    func testAllFallsBackToUntaggedDefaultWhenNoLanguageMatch() {
        // An *untagged* default is the best guess for genuinely untagged content,
        // so it is still honored.
        let candidates = [sub(0, "fr"), sub(1, nil, isDefault: true)]
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .all, preferredLanguage: "en"),
            .select(id: 1)
        )
    }

    func testAllWithNoMatchAndNoDefaultIsNone() {
        let candidates = [sub(0, "fr"), sub(1, "de")]
        XCTAssertEqual(
            SubtitleSelector.decide(candidates: candidates, mode: .all, preferredLanguage: "en"),
            .none
        )
    }
}

final class ImageSubtitleRoutingTests: XCTestCase {
    func testRegularTextIsNotAnEquivalentForSDHBitmap() {
        var bitmap = imageSub(2, "en")
        bitmap.isHearingImpaired = true
        let plain = textSub(3, "en")
        XCTAssertTrue([plain, bitmap].defaultSubtitleNeedsHybridEngine(
            mode: .all, preferredLanguage: "en", hearingImpairedPreference: .preferSDH))
        var accessibleText = textSub(4, "eng")
        accessibleText.isHearingImpaired = true
        XCTAssertFalse([bitmap, accessibleText].defaultSubtitleNeedsHybridEngine(
            mode: .all, preferredLanguage: "en", hearingImpairedPreference: .onlySDH))
    }

    private func textSub(_ id: Int, _ lang: String?, forced: Bool = false, isDefault: Bool = false) -> MediaTrack {
        MediaTrack(id: id, kind: .subtitle, displayTitle: lang ?? "Sub", language: lang,
                   isDefault: isDefault, isForced: forced,
                   deliverySource: .localFile(
                       URL(fileURLWithPath: "/tmp/sub/\(id).vtt")
                   ),
                   isImageBasedSubtitle: false)
    }
    private func imageSub(_ id: Int, _ lang: String?, forced: Bool = false, isDefault: Bool = false) -> MediaTrack {
        MediaTrack(id: id, kind: .subtitle, displayTitle: lang ?? "PGS", language: lang,
                   isDefault: isDefault, isForced: forced,
                   isImageBasedSubtitle: true)
    }

    func testImageOnlySubtitleNeedsHybrid() {
        let tracks = [imageSub(2, "en")]
        XCTAssertTrue(tracks.defaultSubtitleNeedsHybridEngine(mode: .all, preferredLanguage: "en"))
    }

    func testTextSubtitleStaysNative() {
        let tracks = [textSub(2, "en")]
        XCTAssertFalse(tracks.defaultSubtitleNeedsHybridEngine(mode: .all, preferredLanguage: "en"))
    }

    func testEmbeddedTextSubtitleWithoutDeliveryURLStaysNative() {
        // Plex serves embedded SRT with no sidecar source, but the
        // codec is text, so it must NOT be treated as image-based (which would
        // force the hybrid engine and crash on multichannel → needless transcode).
        let embedded = MediaTrack(id: 2, kind: .subtitle, displayTitle: "English (SRT)",
                                  language: "en", isDefault: true, isForced: false,
                                  isImageBasedSubtitle: false)
        XCTAssertFalse([embedded].defaultSubtitleNeedsHybridEngine(mode: .all, preferredLanguage: "en"))
    }

    func testImageSubtitleWithTextEquivalentStaysNative() {
        // Same language + forced-ness available as text → native can show that.
        let tracks = [imageSub(2, "en"), textSub(3, "en")]
        XCTAssertFalse(tracks.defaultSubtitleNeedsHybridEngine(mode: .all, preferredLanguage: "en"))
    }

    func testImageSubtitleWithDifferentLanguageTextStillNeedsHybrid() {
        // The user's language is only available as an image sub.
        let tracks = [imageSub(2, "en"), textSub(3, "fr")]
        XCTAssertTrue(tracks.defaultSubtitleNeedsHybridEngine(mode: .all, preferredLanguage: "en"))
    }

    func testNoSubtitleSelectedDoesNotNeedHybrid() {
        // mode .all, no language match, no default → nothing selected.
        let tracks = [imageSub(2, "fr"), imageSub(3, "de")]
        XCTAssertFalse(tracks.defaultSubtitleNeedsHybridEngine(mode: .all, preferredLanguage: "en"))
    }

    func testForcedImageSubtitleNeedsHybridInForcedOnlyMode() {
        let tracks = [textSub(2, "en"), imageSub(3, "en", forced: true)]
        XCTAssertTrue(tracks.defaultSubtitleNeedsHybridEngine(mode: .forcedOnly, preferredLanguage: "en"))
    }

    func testDefaultSubtitleSelectionReturnsChosenTrack() {
        let tracks = [textSub(2, "fr"), imageSub(3, "en")]
        XCTAssertEqual(tracks.defaultSubtitleSelection(mode: .all, preferredLanguage: "en")?.id, 3)
    }

    func testEmptyTracksDoNotNeedHybrid() {
        let tracks: [MediaTrack] = []
        XCTAssertFalse(tracks.defaultSubtitleNeedsHybridEngine(mode: .all, preferredLanguage: "en"))
    }
}

final class LanguageMatchTests: XCTestCase {
    func testMatchesTwoAndThreeLetterCodes() {
        XCTAssertTrue(LanguageMatch.matches("en", "eng"))
        XCTAssertTrue(LanguageMatch.matches("fra", "fre"))
        XCTAssertTrue(LanguageMatch.matches("es", "spa"))
        XCTAssertTrue(LanguageMatch.matches("en-US", "eng"))
    }

    func testDoesNotMatchDifferentLanguages() {
        XCTAssertFalse(LanguageMatch.matches("en", "fr"))
        XCTAssertFalse(LanguageMatch.matches("spa", "deu"))
        XCTAssertFalse(LanguageMatch.matches(nil, "en"))
    }

    func testAlpha3Conversion() {
        XCTAssertEqual(LanguageMatch.alpha3("en"), "eng")
        XCTAssertEqual(LanguageMatch.alpha3("fr"), "fra")
        XCTAssertEqual(LanguageMatch.alpha3("eng"), "eng")
        XCTAssertEqual(LanguageMatch.alpha3("es"), "spa")
    }
}

final class SubtitleSuitabilityTests: XCTestCase {
    private func subtitle(_ lang: String?) -> MediaTrack {
        MediaTrack(id: 1, kind: .subtitle, displayTitle: "Sub", language: lang)
    }

    func testNoSubtitlesIsNotSuitable() {
        let tracks = [MediaTrack(id: 0, kind: .audio, displayTitle: "Audio", language: "en")]
        XCTAssertFalse(tracks.hasSuitableSubtitle(forLanguage: "en"))
    }

    func testMatchingLanguageIsSuitable() {
        XCTAssertTrue([subtitle("eng")].hasSuitableSubtitle(forLanguage: "en"))
    }

    func testNonMatchingLanguageIsNotSuitable() {
        XCTAssertFalse([subtitle("fre")].hasSuitableSubtitle(forLanguage: "en"))
    }

    func testNilLanguageMeansAnySubtitleSuffices() {
        XCTAssertTrue([subtitle("fre")].hasSuitableSubtitle(forLanguage: nil))
    }
}

final class RemoteSubtitleBestMatchTests: XCTestCase {
    func testHashMatchDefaultsToUnconfirmedAndParticipatesInValueEquality() {
        let original = RemoteSubtitle(id: "subtitle", name: "English.srt")
        XCTAssertFalse(original.isHashMatch)
        var confirmed = original
        confirmed.isHashMatch = true
        XCTAssertNotEqual(original, confirmed)
        XCTAssertEqual(original.id, confirmed.id)
    }

    func testHashMatchMetadataSurvivesSortingWithoutChangingSelectionPolicy() {
        let confirmed = RemoteSubtitle(
            id: "confirmed", name: "English.srt", language: "eng",
            communityRating: 1, isHashMatch: true
        )
        let popular = RemoteSubtitle(
            id: "popular", name: "English.srt", language: "eng", communityRating: 9
        )
        let sorted = [confirmed, popular].applying(.default)
        XCTAssertEqual(sorted.map(\.id), ["popular", "confirmed"])
        XCTAssertEqual(sorted.map(\.isHashMatch), [false, true])
        XCTAssertEqual(sorted.bestMatch(forLanguage: "eng")?.id, "popular")
    }

    private func remote(_ id: String, lang: String?, rating: Double? = nil, downloads: Int? = nil, forced: Bool = false) -> RemoteSubtitle {
        RemoteSubtitle(id: id, name: id, language: lang, communityRating: rating, downloadCount: downloads, isForced: forced)
    }

    func testEmptyReturnsNil() {
        XCTAssertNil([RemoteSubtitle]().bestMatch(forLanguage: "en"))
    }

    func testPrefersMatchingLanguage() {
        let results = [remote("a", lang: "fre", rating: 10), remote("b", lang: "eng", rating: 1)]
        XCTAssertEqual(results.bestMatch(forLanguage: "en")?.id, "b")
    }

    func testRanksByRatingThenDownloads() {
        let results = [
            remote("a", lang: "eng", rating: 8, downloads: 10),
            remote("b", lang: "eng", rating: 9, downloads: 1),
            remote("c", lang: "eng", rating: 9, downloads: 50)
        ]
        XCTAssertEqual(results.bestMatch(forLanguage: "en")?.id, "c")
    }

    func testForcedModePrefersForced() {
        let results = [remote("a", lang: "eng", rating: 9), remote("b", lang: "eng", rating: 1, forced: true)]
        XCTAssertEqual(results.bestMatch(forLanguage: "en", mode: .forcedOnly)?.id, "b")
    }

    func testAllModePrefersNonForced() {
        let results = [remote("a", lang: "eng", rating: 1, forced: true), remote("b", lang: "eng", rating: 1)]
        XCTAssertEqual(results.bestMatch(forLanguage: "en", mode: .all)?.id, "b")
    }

    // MARK: - SDH / Forced accessibility preference

    private func hi(_ id: String, lang: String?, rating: Double? = nil, downloads: Int? = nil, forced: Bool = false, sdh: Bool = false) -> RemoteSubtitle {
        RemoteSubtitle(id: id, name: id, language: lang, communityRating: rating, downloadCount: downloads, isForced: forced, isHearingImpaired: sdh)
    }

    func testDefaultPreferNonSDHDeRanksHigherRatedSDH() {
        // A higher-rated SDH candidate must NOT win under the default prefer-non-SDH.
        let results = [
            hi("sdh", lang: "eng", rating: 9, sdh: true),
            hi("plain", lang: "eng", rating: 5, sdh: false)
        ]
        XCTAssertEqual(results.bestMatch(forLanguage: "en")?.id, "plain",
                       "prefer-non-SDH default outranks a more-highly-rated SDH sub")
    }

    func testPreferSDHRanksSDHFirst() {
        let results = [
            hi("sdh", lang: "eng", rating: 1, sdh: true),
            hi("plain", lang: "eng", rating: 9, sdh: false)
        ]
        let pref = SubtitleSearchPreference(hearingImpaired: .preferSDH)
        XCTAssertEqual(results.bestMatch(forLanguage: "en", preference: pref)?.id, "sdh")
    }

    func testOnlySDHFiltersOutNonSDH() {
        let results = [
            hi("sdh", lang: "eng", rating: 1, sdh: true),
            hi("plain", lang: "eng", rating: 9, sdh: false)
        ]
        let pref = SubtitleSearchPreference(hearingImpaired: .onlySDH)
        XCTAssertEqual(results.bestMatch(forLanguage: "en", preference: pref)?.id, "sdh")
    }

    func testOnlySDHDoesNotSilentlyDownloadRegularSubtitles() {
        let results = [hi("a", lang: "eng", rating: 5), hi("b", lang: "eng", rating: 9)]
        let pref = SubtitleSearchPreference(hearingImpaired: .onlySDH)
        XCTAssertNil(results.bestMatch(forLanguage: "en", preference: pref))
    }

    func testRequireLanguageMatchReturnsNilWhenNoLanguageMatch() {
        let results = [remote("a", lang: "fre", rating: 10)]
        XCTAssertNil(results.bestMatch(forLanguage: "en", requireLanguageMatch: true),
                     "auto-download must not attach a wrong-language sub")
        XCTAssertEqual(results.bestMatch(forLanguage: "en", requireLanguageMatch: false)?.id, "a",
                       "manual/fallback path still returns something")
    }

    func testForcedOnlyModeOverridesForcedPreference() {
        // mode .forcedOnly must win even if the profile prefers non-forced.
        let results = [remote("a", lang: "eng", rating: 9), remote("b", lang: "eng", rating: 1, forced: true)]
        let pref = SubtitleSearchPreference(forced: .preferNonForced)
        XCTAssertEqual(results.bestMatch(forLanguage: "en", mode: .forcedOnly, preference: pref)?.id, "b")
    }

    func testApplyingSortsByPreferenceAndKeepsSDHRestrictionsStrict() {
        let results = [
            hi("plain", lang: "eng", rating: 9, sdh: false),
            hi("sdh", lang: "eng", rating: 1, sdh: true)
        ]
        // Prefer SDH → sdh first, plain still present.
        let ordered = results.applying(SubtitleSearchPreference(hearingImpaired: .preferSDH))
        XCTAssertEqual(ordered.map(\.id), ["sdh", "plain"])
        // Only-SDH with an SDH present → filters to just sdh.
        XCTAssertEqual(results.applying(SubtitleSearchPreference(hearingImpaired: .onlySDH)).map(\.id), ["sdh"])
        // Only SDH is strict even when no result is labelled.
        let nonSDH = [hi("a", lang: "eng", rating: 1), hi("b", lang: "eng", rating: 2)]
        XCTAssertTrue(nonSDH.applying(SubtitleSearchPreference(hearingImpaired: .onlySDH)).isEmpty)
        XCTAssertTrue([hi("sdh", lang: "en", sdh: true)].applying(.init(hearingImpaired: .onlyNonSDH)).isEmpty)
    }

    func testNameSuggestsHearingImpairedWordBoundary() {
        XCTAssertTrue(RemoteSubtitle.nameSuggestsHearingImpaired("Movie.2020.en.SDH.srt"))
        XCTAssertTrue(RemoteSubtitle.nameSuggestsHearingImpaired("Show S01E01 [HI]"))
        XCTAssertTrue(RemoteSubtitle.nameSuggestsHearingImpaired("Episode (hearing impaired)"))
        XCTAssertTrue(RemoteSubtitle.nameSuggestsHearingImpaired("english-cc"))
        // Must NOT false-positive on substrings.
        XCTAssertFalse(RemoteSubtitle.nameSuggestsHearingImpaired("Hindi"))
        XCTAssertFalse(RemoteSubtitle.nameSuggestsHearingImpaired("Ghibli.eng.srt"))
        XCTAssertFalse(RemoteSubtitle.nameSuggestsHearingImpaired("Chino"))
    }
}


final class SubtitleBehaviorTests: XCTestCase {
    func testRoundTripWithSubtitleFields() throws {
        var settings = SubtitleBehavior.default
        settings.autoDownloadSubtitles = true
        settings.subtitleMode = .forcedOnly
        settings.preferredSubtitleLanguage = "fr"

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(SubtitleBehavior.self, from: data)
        XCTAssertEqual(decoded, settings)
    }

    func testDefaultsAreSafe() {
        XCTAssertFalse(SubtitleBehavior.default.autoDownloadSubtitles)
        XCTAssertEqual(SubtitleBehavior.default.subtitleMode, .all)
        XCTAssertNil(SubtitleBehavior.default.preferredSubtitleLanguage)
    }

    func testLegacyCaptionSettingsMigratesIntoSplitModels() throws {
        // A blob persisted by an older build under the legacy CaptionSettings
        // shape, carrying both appearance and behaviour fields.
        let legacyJSON = """
        {"fontScale":1.5,"textColor":{"red":1,"green":1,"blue":1,"alpha":1},
        "backgroundColor":{"red":0,"green":0,"blue":0,"alpha":0.5},
        "edgeStyle":"uniform","followsSystemStyle":false,
        "autoDownloadSubtitles":true,"subtitleMode":"forcedOnly",
        "preferredSubtitleLanguage":"fr"}
        """
        let legacy = try JSONDecoder().decode(LegacyCaptionSettings.self, from: Data(legacyJSON.utf8))

        // Behaviour half of the migration.
        let behavior = SubtitleBehavior(from: legacy)
        XCTAssertTrue(behavior.autoDownloadSubtitles)
        XCTAssertEqual(behavior.subtitleMode, .forcedOnly)
        XCTAssertEqual(behavior.preferredSubtitleLanguage, "fr")

        // Appearance half of the migration. The legacy `.uniform` edge folds
        // into the single Outline (border) control (see SubtitleStyle), so the
        // migrated style carries the outline via `border`, not the edge.
        let style = SubtitleStyle(from: legacy)
        XCTAssertEqual(style.fontScale, 1.5)
        XCTAssertEqual(style.edge.style, .none)
        XCTAssertTrue(style.border.isEnabled)
        XCTAssertFalse(style.followsSystemStyle)
    }

    func testLegacyFollowSystemStyleNormalizesToPlozzRendering() throws {
        // The old flag was honoured only on the AVPlayer path and is ignored by
        // Plozz's own overlay renderer, so migration deliberately normalises it to
        // `false` (Plozz owns subtitle appearance everywhere) rather than carrying
        // a legacy `true` that would render inconsistently across the two paths.
        let legacyJSON = """
        {"fontScale":1.0,"textColor":{"red":1,"green":1,"blue":1,"alpha":1},
        "backgroundColor":{"red":0,"green":0,"blue":0,"alpha":0.5},
        "edgeStyle":"none","followsSystemStyle":true}
        """
        let legacy = try JSONDecoder().decode(LegacyCaptionSettings.self, from: Data(legacyJSON.utf8))
        let style = SubtitleStyle(from: legacy)
        XCTAssertFalse(style.followsSystemStyle)
    }

    func testLegacyDecodeFallsBackForMissingBehaviourFields() throws {
        // JSON persisted before the subtitle behaviour fields existed: only the
        // old appearance keys are present, so behaviour must fall back to defaults.
        let legacyJSON = """
        {"fontScale":1.5,"textColor":{"red":1,"green":1,"blue":1,"alpha":1},
        "backgroundColor":{"red":0,"green":0,"blue":0,"alpha":0.5},
        "edgeStyle":"uniform","followsSystemStyle":false}
        """
        let legacy = try JSONDecoder().decode(LegacyCaptionSettings.self, from: Data(legacyJSON.utf8))
        let behavior = SubtitleBehavior(from: legacy)

        XCTAssertFalse(behavior.autoDownloadSubtitles)
        XCTAssertEqual(behavior.subtitleMode, .all)
        XCTAssertNil(behavior.preferredSubtitleLanguage)
    }

    func testResolvedPreferredLanguageUsesExplicitChoice() {
        var settings = SubtitleBehavior.default
        settings.preferredSubtitleLanguage = "de"
        XCTAssertEqual(settings.resolvedPreferredLanguage, "de")
    }
}
