import XCTest
@testable import CoreModels

final class TrackLabelingTests: XCTestCase {

    // MARK: language name resolution

    func testLanguageNameResolvesAlpha2AndAlpha3() {
        XCTAssertEqual(TrackLabeling.languageName(forCode: "en"), "English")
        XCTAssertEqual(TrackLabeling.languageName(forCode: "eng"), "English")
        XCTAssertEqual(TrackLabeling.languageName(forCode: "fra"), "French")
        XCTAssertEqual(TrackLabeling.languageName(forCode: "fre"), "French")
        XCTAssertEqual(TrackLabeling.languageName(forCode: "es"), "Spanish")
    }

    func testLanguageNameRejectsNilEmptyAndUnknown() {
        XCTAssertNil(TrackLabeling.languageName(forCode: nil))
        XCTAssertNil(TrackLabeling.languageName(forCode: ""))
        // "und"/"mis" are placeholders, not real languages → no echoed code.
        XCTAssertNil(TrackLabeling.languageName(forCode: "zzz"))
    }

    // MARK: generic-title detection

    func testGenericTitles() {
        XCTAssertTrue(TrackLabeling.isGenericTitle("Track 8"))
        XCTAssertTrue(TrackLabeling.isGenericTitle("Track 8 (pgssub)"))
        XCTAssertTrue(TrackLabeling.isGenericTitle("Subtitle 3"))
        XCTAssertTrue(TrackLabeling.isGenericTitle("subrip"))
        XCTAssertTrue(TrackLabeling.isGenericTitle("  "))
        XCTAssertTrue(TrackLabeling.isGenericTitle(nil))
    }

    func testMeaningfulTitlesAreNotGeneric() {
        XCTAssertFalse(TrackLabeling.isGenericTitle("English"))
        XCTAssertFalse(TrackLabeling.isGenericTitle("Director Commentary"))
        XCTAssertFalse(TrackLabeling.isGenericTitle("English - Dolby Digital - 5.1"))
    }

    func testAudioDescriptionRemainsDistinctFromCommentaryAndCustomNames() {
        for (title, expected) in [
            ("", [.format("AAC Stereo"), .audioDescription]),
            ("AD", [.format("AAC Stereo"), .audioDescription]),
            ("Audio Description", [.format("AAC Stereo"), .audioDescription]),
            ("Narration [Fixture]", [.title("Narration [Fixture]"), .format("AAC Stereo"), .audioDescription])
        ] as [(String, [TrackLabel.Qualifier])] {
            XCTAssertEqual(
                TrackLabeling.audioLabel(
                    displayTitle: "English", sourceTitle: title, language: "en", codec: "aac", channels: 2,
                    isVisualImpaired: true, trackID: 1, locale: Locale(identifier: "en")
                ),
                TrackLabel(base: .content("English"), qualifiers: expected)
            )
        }
        let unflagged = TrackLabeling.audioLabel(
            displayTitle: "English", sourceTitle: "AD", language: "en", codec: "aac",
            channels: 2, trackID: 1, locale: Locale(identifier: "en")
        )
        XCTAssertTrue(unflagged.qualifiers.contains(.title("AD")))
        XCTAssertFalse(unflagged.qualifiers.contains(.audioDescription))
    }

    func testAudioDescriptionEnrichmentRequiresMatchingAudioIdentity() {
        let engine = MediaTrack(id: 1, kind: .audio, displayTitle: "English", language: "en")
        var provider = MediaTrack(
            id: 1, kind: .audio, displayTitle: "English", language: "eng", isVisualImpaired: true
        )
        XCTAssertTrue(engine.enriched(withProvider: provider).isVisualImpaired)
        XCTAssertFalse(engine.enriched(withProvider: provider).isCommentary)
        provider.id = 2
        XCTAssertFalse(engine.enriched(withProvider: provider).isVisualImpaired)
        provider.id = 1
        provider.language = "fr"
        XCTAssertFalse(engine.enriched(withProvider: provider).isVisualImpaired)
        provider.language = "en"
        provider.kind = .subtitle
        XCTAssertFalse(engine.enriched(withProvider: provider).isVisualImpaired)
    }

    // MARK: subtitle labels

    func testRealWorldSubtitleNamesPreserveTranslationEditionAndAccessibilityDetails() {
        // Track-name metadata only; no subtitle dialogue or media is copied.
        // https://github.com/ShokoAnime/ShokoServer/blob/89901b743fa1e65787f5fc24e003cb61d89ad7e9/Shoko.Server/MediaInfo/examples/mediainfo.json
        // https://github.com/ledxdeliveryflopp/MKVRebuilder/blob/428b203059a9e120c6b18bf753a322bf42be1e39/track_info.json
        // https://github.com/jellyfin/jellyfin/issues/15222
        let samples = [
            ("Signs & Songs [MangaUK (Lyrics by Kiyoshi)]", "en"),
            ("Closed Captions [MangaUK (Lyrics by Kiyoshi)]", "en"),
            ("Full Subs [MangaUK (Lyrics by ZetaRebel)]", "en"),
            ("Full Subs [Funimation (Lyrics by ZetaRebel)]", "en"),
            ("Chinese (Cantonese)", "zh"),
            ("Chinese (Mandarin Simplified)", "zh"),
            ("Chinese (Mandarin Traditional)", "zh"),
            ("Portuguese (Iberian)", "pt"),
            ("Spanish (Castilian)", "es"),
            ("Spanish (Latin American)", "es"),
            ("full, Blu-Ray", "ru"),
            ("SDH-Colored", "en"),
            ("Commentary by Director Ridley Scott", "en"),
            ("Full [Tarulia edit]", "en"),
            ("Full Subtitles [Harunatsu Modified]", "en"),
            ("Signs/Songs [Harunatsu Modified]", "zxx"),
            ("forced", "ru")
        ]
        for (title, language) in samples {
            for localeID in ["en", "es"] {
                let locale = Locale(identifier: localeID)
                let label = TrackLabeling.subtitleLabel(
                    displayTitle: "Track 3", sourceTitle: title, language: language, codec: "ass",
                    isForced: false, isImageBased: false, trackID: 3, locale: locale
                )
                if label.base != .content(title) {
                    XCTAssertTrue(label.qualifiers.contains(.title(title)), "\(localeID): \(title)")
                }
                XCTAssertFalse(label.qualifiers.contains(.forced), "A name must not invent a forced disposition.")
            }
        }
    }

    func testContainerSubtitleNamesSurviveAlongsideLocalizedLanguageAndFlags() {
        for title in ["Full subs", "Signs & Songs", "English - Signs & Songs", "Track 3 (Signs & Songs)"] {
            let label = TrackLabeling.subtitleLabel(
                displayTitle: "English (Forced)", sourceTitle: title, language: "en", codec: "subrip",
                isForced: true, isImageBased: false, trackID: 3, locale: Locale(identifier: "es")
            )
            XCTAssertEqual(label, TrackLabel(
                base: .content("Inglés"), qualifiers: [.title(title), .forced]
            ))
        }
    }

    func testMissingGenericAndAlreadyRepresentedContainerNamesKeepExistingLabels() {
        for title in [nil, "", " \n ", "Track 3", "Track 3 (subrip)", "English", "English (SDH)", "SDH"] {
            XCTAssertEqual(
                TrackLabeling.subtitleLabel(
                    displayTitle: "English (SDH)", sourceTitle: title, language: "en", codec: "srt",
                    isForced: false, isImageBased: false, trackID: 3, locale: Locale(identifier: "es")
                ),
                TrackLabel(base: .content("Inglés"), qualifiers: [.hearingImpaired])
            )
        }
        XCTAssertEqual(
            TrackLabeling.subtitleLabel(
                displayTitle: "Track 3", sourceTitle: "Signs & Songs", language: nil, codec: "srt",
                isForced: false, isImageBased: false, trackID: 3
            ),
            TrackLabel(base: .content("Signs & Songs"))
        )
        XCTAssertEqual(
            TrackLabeling.subtitleLabel(
                displayTitle: "French VFQ", sourceTitle: "French (VFQ)", language: "fr", codec: "srt",
                isForced: false, isImageBased: false, trackID: 3, locale: Locale(identifier: "es")
            ),
            TrackLabel(base: .content("Francés"), qualifiers: [.version("VFQ")])
        )
    }

    func testUnrepresentedSourceVersionsSurviveInconsistentDisplayMetadata() {
        // Synthetic conflicting metadata: preserve the source, not a guessed correction.
        for localeID in ["en", "es"] {
            let locale = Locale(identifier: localeID)
            for sourceTitle in ["French (VFQ)", "French (VFF VFQ)"] {
                let subtitle = TrackLabeling.subtitleLabel(
                    displayTitle: "French VFF", sourceTitle: sourceTitle, language: "fr", codec: "srt",
                    isForced: false, isImageBased: false, trackID: 3, locale: locale
                )
                let audio = TrackLabeling.audioLabel(
                    displayTitle: "French VFF", sourceTitle: sourceTitle, language: "fr",
                    trackID: 3, locale: locale
                )
                XCTAssertTrue(subtitle.qualifiers.contains(.title(sourceTitle)), "\(localeID): \(sourceTitle)")
                XCTAssertTrue(audio.qualifiers.contains(.title(sourceTitle)), "\(localeID): \(sourceTitle)")
            }
            XCTAssertEqual(
                TrackLabeling.audioLabel(
                    displayTitle: "French VFF", sourceTitle: "VFF", language: "fr", trackID: 3, locale: locale
                ),
                TrackLabeling.audioLabel(displayTitle: "French VFF", language: "fr", trackID: 3, locale: locale),
                "A version actually shown in the base or qualifiers should not be repeated."
            )
        }
    }

    func testContainerAudioNamesRetainLanguageAndFormatWithoutDuplicatingExistingNames() {
        XCTAssertEqual(
            TrackLabeling.audioLabel(
                displayTitle: "English (AAC Stereo)", sourceTitle: "Director Commentary",
                language: "en", codec: "aac", channels: 2, trackID: 1, locale: Locale(identifier: "en")
            ),
            TrackLabel(base: .content("English"), qualifiers: [.title("Director Commentary"), .format("AAC Stereo")])
        )
        for title in [nil, "", "English", "AAC Stereo", "English AAC Stereo"] {
            XCTAssertEqual(
                TrackLabeling.audioLabel(
                    displayTitle: "English (AAC Stereo)", sourceTitle: title,
                    language: "en", codec: "aac", channels: 2, trackID: 1, locale: Locale(identifier: "en")
                ),
                TrackLabel(base: .content("English"), qualifiers: [.format("AAC Stereo")])
            )
        }
        XCTAssertEqual(
            TrackLabeling.audioLabel(
                displayTitle: "English Director Commentary", sourceTitle: "Director Commentary",
                language: "en", codec: "aac", channels: 2, trackID: 1, locale: Locale(identifier: "en")
            ),
            TrackLabel(base: .content("English Director Commentary"), qualifiers: [.format("AAC Stereo")])
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(
                displayTitle: "English", sourceTitle: "1.5", language: "en", codec: "aac", channels: 6,
                trackID: 1, locale: Locale(identifier: "en")
            ),
            TrackLabel(base: .content("English"), qualifiers: [.title("1.5"), .format("AAC 5.1")]),
            "A custom name must not disappear merely because it reorders format tokens."
        )
    }

    func testSourceTitleEnrichmentRequiresMatchingIdentityAndPreservesEngineName() {
        let provider = MediaTrack(
            id: 3, kind: .subtitle, displayTitle: "English", sourceTitle: "Signs & Songs", language: "en"
        )
        let engine = MediaTrack(id: 3, kind: .subtitle, displayTitle: "English", language: "en")
        let enriched = engine.enriched(withProvider: provider)
        XCTAssertEqual(enriched.sourceTitle, "Signs & Songs")
        XCTAssertEqual(enriched.displayTitle, "English")
        XCTAssertEqual(enriched.enriched(withProvider: provider), enriched)
        var namedEngine = engine
        namedEngine.sourceTitle = "Full subs"
        XCTAssertEqual(namedEngine.enriched(withProvider: provider).sourceTitle, "Full subs")
        namedEngine.sourceTitle = "Track 3 (Full subs)"
        XCTAssertEqual(namedEngine.enriched(withProvider: provider).sourceTitle, "Track 3 (Full subs)")
        var mismatch = provider
        mismatch.id = 4
        XCTAssertNil(engine.enriched(withProvider: mismatch).sourceTitle)
        mismatch = provider
        mismatch.kind = .audio
        XCTAssertNil(engine.enriched(withProvider: mismatch).sourceTitle)
        mismatch = provider
        mismatch.language = "fr"
        XCTAssertNil(engine.enriched(withProvider: mismatch).sourceTitle)
    }

    func testSubtitleLabelUsesResolvedLanguage() {
        let label = TrackLabeling.subtitleLabel(
            displayTitle: "Track 3", language: "eng", codec: "subrip",
            isForced: false, isImageBased: false, trackID: 3
        )
        XCTAssertEqual(label, TrackLabel(base: .content("English")))
    }

    func testSubtitleLabelAppendsForced() {
        let label = TrackLabeling.subtitleLabel(
            displayTitle: "English", language: "en", codec: "subrip",
            isForced: true, isImageBased: false, trackID: 1
        )
        XCTAssertEqual(label, TrackLabel(base: .content("English"), qualifiers: [.forced]))
    }

    func testSubtitleLabelImageGetsFormatHint() {
        let label = TrackLabeling.subtitleLabel(
            displayTitle: "Spanish", language: "spa", codec: "pgssub",
            isForced: false, isImageBased: true, trackID: 4
        )
        XCTAssertEqual(label, TrackLabel(base: .content("Spanish"), qualifiers: [.format("PGS")]))
    }

    func testSubtitleLabelUntaggedImageStaysTrackNumberWithHint() {
        let label = TrackLabeling.subtitleLabel(
            displayTitle: "Track 8 (pgssub)", language: nil, codec: "pgssub",
            isForced: false, isImageBased: true, trackID: 8
        )
        XCTAssertEqual(label, TrackLabel(base: .trackNumber(8), qualifiers: [.format("PGS")]))
    }

    func testSubtitleLabelUsesDetectedLanguageWithAutoMarker() {
        let label = TrackLabeling.subtitleLabel(
            displayTitle: "Track 2", language: nil, codec: "subrip",
            isForced: false, isImageBased: false, detectedLanguage: "es", trackID: 2
        )
        XCTAssertEqual(label, TrackLabel(base: .content("Spanish"), qualifiers: [.autoDetected]))
    }

    func testSubtitleLabelPrefersProviderLanguageOverDetected() {
        let label = TrackLabeling.subtitleLabel(
            displayTitle: "Track 2", language: "en", codec: "subrip",
            isForced: false, isImageBased: false, detectedLanguage: "es", trackID: 2
        )
        XCTAssertEqual(label, TrackLabel(base: .content("English")))
    }

    func testSubtitleLabelDetectsSDHFromTitle() {
        let label = TrackLabeling.subtitleLabel(
            displayTitle: "English (SDH)", language: "en", codec: "subrip",
            isForced: false, isImageBased: false, trackID: 5
        )
        XCTAssertEqual(label, TrackLabel(base: .content("English"), qualifiers: [.hearingImpaired]))
    }

    /// Qualifier ORDER is meaningful (the view joins them with ", " in whatever
    /// order the array holds) and was previously unobservable — the old `String`
    /// return type only let a test assert the fully-joined text, not that the
    /// pieces themselves are correctly split and sequenced. This exercises every
    /// subtitle qualifier at once and pins the order: Forced, SDH, Commentary,
    /// format hint, then "auto".
    func testSubtitleLabelQualifierOrder() {
        let label = TrackLabeling.subtitleLabel(
            displayTitle: "Track 9", language: nil, codec: "pgssub",
            isForced: true, isImageBased: true,
            isHearingImpaired: true, isCommentary: true,
            detectedLanguage: "es", trackID: 9
        )
        XCTAssertEqual(label, TrackLabel(
            base: .content("Spanish"),
            qualifiers: [.forced, .hearingImpaired, .commentary, .format("PGS"), .autoDetected]
        ))
    }

    func testSubtitleVersionsSurviveAppLocalesAndAccessibilityQualifiers() {
        for version in ["VFQ", "VFF", "VFI", "VFB", "VQ", "VOF", "VOQ"] {
            for localeID in ["en", "fr", "es"] {
                let locale = Locale(identifier: localeID)
                let language = TrackLabeling.languageName(forCode: "fr", in: locale)!
                let label = TrackLabeling.subtitleLabel(
                    displayTitle: "French (\(version.lowercased())) [SDH]", language: "fra", codec: "pgssub",
                    isForced: true, isImageBased: true, isCommentary: true,
                    trackID: 8, locale: locale
                )
                XCTAssertEqual(label, TrackLabel(
                    base: .content(language),
                    qualifiers: [.version(version), .forced, .hearingImpaired, .commentary, .format("PGS")]
                ))
            }
        }
    }

    func testSubtitleVersionTagsAreExplicitDeduplicatedAndIndependentOfLanguageDetection() {
        for title in ["French", "Track 1", "VF2", "FR2", "VOSTFR", "encoderVFQ", "VFQuality", "VFQ2"] {
            let label = TrackLabeling.subtitleLabel(
                displayTitle: title, language: "fr", codec: "subrip",
                isForced: true, isImageBased: false, trackID: 1, locale: Locale(identifier: "en")
            )
            XCTAssertEqual(label, TrackLabel(base: .content("French"), qualifiers: [.forced]), title)
        }
        let untagged = TrackLabeling.subtitleLabel(
            displayTitle: "VFQ", language: nil, codec: "subrip",
            isForced: false, isImageBased: false, trackID: 1, locale: Locale(identifier: "en")
        )
        XCTAssertEqual(untagged, TrackLabel(base: .content("VFQ")), "Version tags cannot invent a language.")
        let detected = TrackLabeling.subtitleLabel(
            displayTitle: "VFQ / vfq", language: nil, codec: "subrip",
            isForced: true, isImageBased: false, detectedLanguage: "fr",
            trackID: 1, locale: Locale(identifier: "en")
        )
        XCTAssertEqual(detected, TrackLabel(
            base: .content("French"), qualifiers: [.version("VFQ"), .forced, .autoDetected]
        ))
    }

    func testRegionalAndExtendedSubtitleLanguagesRemainDistinct() {
        let cases = [
            ("fr-CA", "French (Canada)"), ("fra_CA", "French (Canada)"),
            ("fr-FR", "French (France)"), ("pt-BR", "Portuguese (Brazil)"),
            ("pt-PT", "Portuguese (Portugal)"), ("es-419", "Spanish (Latin America)"),
            ("es-ES", "Spanish (Spain)"), ("zh-yue", "Cantonese"), ("yue", "Cantonese"),
            ("cmn", "Mandarin"), ("zh-Hant", "Chinese, Traditional"),
            ("sr-Cyrl", "Serbian (Cyrillic)"), ("en-US-u-ca-buddhist", "English (United States)")
        ]
        for (code, expected) in cases {
            XCTAssertEqual(
                TrackLabeling.subtitleLabel(
                    displayTitle: "Subtitle 1", language: code, codec: "subrip",
                    isForced: false, isImageBased: false, trackID: 1, locale: Locale(identifier: "en")
                ),
                TrackLabel(base: .content(expected)), code
            )
        }
        XCTAssertEqual(
            TrackLabeling.subtitleLabel(
                displayTitle: "French (VFQ)", language: "fr-CA", codec: "subrip",
                isForced: false, isImageBased: false, trackID: 1, locale: Locale(identifier: "fr")
            ),
            TrackLabel(base: .content("Français (Canada)"), qualifiers: [.version("VFQ")])
        )
    }

    func testSubtitleEnrichmentPreservesVersionWithoutOverwritingEngineFacts() {
        let provider = MediaTrack(id: 3, kind: .subtitle, displayTitle: "French (VFQ)", language: "fra")
        let engine = MediaTrack(id: 3, kind: .subtitle, displayTitle: "French", language: "fr-CA",
                                codec: "pgssub", isForced: true, isHearingImpaired: true)
        let merged = engine.enriched(withProvider: provider)
        XCTAssertEqual(merged.displayTitle, "French VFQ")
        XCTAssertEqual(merged.id, engine.id)
        XCTAssertEqual(merged.language, "fr-CA")
        XCTAssertEqual(merged.codec, "pgssub")
        XCTAssertTrue(merged.isForced)
        XCTAssertTrue(merged.isHearingImpaired)
        XCTAssertEqual(merged.enriched(withProvider: provider).displayTitle, merged.displayTitle)
        let explicit = MediaTrack(id: 3, kind: .subtitle, displayTitle: "French (VFF)", language: "fr")
        XCTAssertEqual(explicit.enriched(withProvider: provider).displayTitle, explicit.displayTitle)
        let otherLanguage = MediaTrack(id: 3, kind: .subtitle, displayTitle: "English", language: "en")
        XCTAssertEqual(otherLanguage.enriched(withProvider: provider).displayTitle, "English")
        let audio = MediaTrack(id: 3, kind: .audio, displayTitle: "French", language: "fr")
        XCTAssertEqual(audio.enriched(withProvider: provider).displayTitle, "French")
    }

    // MARK: audio labels

    func testGeneratedAudioTitleUsesKnownFormatWithoutDefaultMarker() {
        for title in ["AC3 5.1 (Default)", "AC-3 - 5.1 (default)", "Dolby Digital 5.1", "AC3"] {
            XCTAssertEqual(
                TrackLabeling.audioLabel(displayTitle: title, language: nil, codec: "ac3", channels: 6, trackID: 1),
                TrackLabel(base: .content("Dolby Digital 5.1")), title
            )
        }
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "E-AC-3 5.1 (Default)", language: nil, codec: "e-ac-3", channels: 6, trackID: 1),
            TrackLabel(base: .content("Dolby Digital+ 5.1"))
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "AAC 2.0 (Default)", language: nil, codec: "aac", channels: 2, trackID: 1),
            TrackLabel(base: .content("AAC Stereo"))
        )
    }

    func testGeneratedAudioTitleKeepsLanguageAndRealQualifiers() {
        for title in ["AC3 5.1 (Default)", "English - AC3 - 5.1 (Default)"] {
            XCTAssertEqual(
                TrackLabeling.audioLabel(
                    displayTitle: title, language: "en", codec: "ac3", channels: 6, isCommentary: true,
                    trackID: 1, locale: Locale(identifier: "en_US")
                ),
                TrackLabel(base: .content("English"), qualifiers: [.format("Dolby Digital 5.1"), .commentary])
            )
        }
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "AC3 5.1 (Default)", language: "en", codec: "ac3", channels: 6,
                                    trackID: 1, locale: Locale(identifier: "es")),
            TrackLabel(base: .content("Inglés"), qualifiers: [.format("Dolby Digital 5.1")])
        )
    }

    func testFormatCleanupDoesNotEraseCustomTitlesOrInventMissingFacts() {
        for title in ["Original theatrical 5.1", "Director's Default"] {
            XCTAssertEqual(
                TrackLabeling.audioLabel(displayTitle: title, language: nil, codec: "ac3", channels: 6, trackID: 1),
                TrackLabel(base: .content(title), qualifiers: [.format("Dolby Digital 5.1")])
            )
        }
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "AC3 5.1 Director's Mix", language: nil, codec: "ac3", channels: 6, trackID: 1),
            TrackLabel(base: .content("AC3 5.1 Director's Mix"))
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "AC3 5.1 (Default)", language: nil, trackID: 1),
            TrackLabel(base: .content("AC3 5.1")), "Do not guess structured codec/channel facts from a title"
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "English Commentary (Default)", language: "en", codec: "ac3", channels: 6, trackID: 1),
            TrackLabel(base: .content("English Commentary"), qualifiers: [.format("Dolby Digital 5.1")])
        )
    }

    func testAudioLabelKeepsRichProviderTitle() {
        let label = TrackLabeling.audioLabel(
            displayTitle: "English - Dolby Digital - 5.1", language: "en", trackID: 1
        )
        XCTAssertEqual(label, TrackLabel(base: .content("English - Dolby Digital - 5.1")))
    }

    func testExplicitFrenchAudioVersionsSurviveAcrossAppLocales() {
        for version in ["VFQ", "VFF", "VFI", "VFB", "VQ", "VOF", "VOQ"] {
            for localeID in ["en", "fr", "es"] {
                let locale = Locale(identifier: localeID)
                let language = TrackLabeling.languageName(forCode: "fr", in: locale)!
                let label = TrackLabeling.audioLabel(
                    displayTitle: "[\(version.lowercased())] (Default)", language: "fra",
                    codec: "dts", channels: 6, trackID: 8, locale: locale
                )
                XCTAssertEqual(label, TrackLabel(
                    base: .content(language), qualifiers: [.version(version), .format("DTS 5.1")]
                ))
            }
        }
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "French VFQ", language: "fr", trackID: 8,
                                    locale: Locale(identifier: "fr")),
            TrackLabel(base: .content("Français"), qualifiers: [.version("VFQ")])
        )
    }

    func testAudioVersionsAreExplicitWholeTokensAndNeverGuessed() {
        for title in ["French", "Track 1", "VF2", "FR2", "VOSTFR", "encoderVFQ", "VFQuality", "VFQ2"] {
            XCTAssertEqual(
                TrackLabeling.audioLabel(displayTitle: title, language: "fr", trackID: 1,
                                        locale: Locale(identifier: "en")),
                TrackLabel(base: .content("French")), title
            )
        }
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "VFQ / vfq", language: "fr", isCommentary: true,
                                    trackID: 1, locale: Locale(identifier: "en")),
            TrackLabel(base: .content("French"), qualifiers: [.version("VFQ"), .commentary])
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "French VFQ", language: "fr", trackID: 1,
                                    locale: Locale(identifier: "en")),
            TrackLabel(base: .content("French VFQ"))
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "VFQ", language: nil, trackID: 1,
                                    locale: Locale(identifier: "en")),
            TrackLabel(base: .content("VFQ")), "A title tag must not manufacture a language code."
        )
    }

    func testExplicitRegionalAndExtendedAudioLanguagesRemainDistinct() {
        let cases = [
            ("fr-CA", "French (Canada)"), ("fra_CA", "French (Canada)"),
            ("fr-FR", "French (France)"), ("pt-BR", "Portuguese (Brazil)"),
            ("pt-PT", "Portuguese (Portugal)"), ("es-419", "Spanish (Latin America)"),
            ("es-ES", "Spanish (Spain)"), ("zh-yue", "Cantonese"), ("yue", "Cantonese"),
            ("cmn", "Mandarin"), ("zh-Hant", "Chinese, Traditional"),
            ("sr-Cyrl", "Serbian (Cyrillic)"), ("en-US-u-ca-buddhist", "English (United States)")
        ]
        for (code, expected) in cases {
            XCTAssertEqual(
                TrackLabeling.audioLabel(displayTitle: "Track 1", language: code, trackID: 1,
                                        locale: Locale(identifier: "en")),
                TrackLabel(base: .content(expected)), code
            )
        }
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "French Commentary", language: "fr-CA",
                                    trackID: 1, locale: Locale(identifier: "en")),
            TrackLabel(base: .content("French (Canada) Commentary"))
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "French (Canada)", language: "fr-CA",
                                    trackID: 1, locale: Locale(identifier: "en")),
            TrackLabel(base: .content("French (Canada)"))
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "VFQ", language: "fr-CA", trackID: 1,
                                    locale: Locale(identifier: "fr")),
            TrackLabel(base: .content("Français (Canada)"), qualifiers: [.version("VFQ")])
        )
    }

    func testVersionEnrichmentRetainsProviderTagsWithoutOverwritingEngineFacts() {
        let provider = MediaTrack(id: 3, kind: .audio, displayTitle: "VFQ", language: "fra")
        for title in ["French", "AC3 5.1", "Director's Mix"] {
            let engine = MediaTrack(id: 3, kind: .audio, displayTitle: title, language: "fr")
            let merged = engine.enriched(withProvider: provider)
            XCTAssertEqual(merged.displayTitle, "\(title) VFQ")
            XCTAssertEqual(merged.id, engine.id)
            XCTAssertEqual(merged.language, engine.language)
            XCTAssertEqual(merged.enriched(withProvider: provider).displayTitle, merged.displayTitle)
        }
        let explicit = MediaTrack(id: 3, kind: .audio, displayTitle: "French VFF", language: "fr")
        XCTAssertEqual(explicit.enriched(withProvider: provider).displayTitle, explicit.displayTitle)
        let differentLanguage = MediaTrack(id: 3, kind: .audio, displayTitle: "English", language: "en")
        XCTAssertEqual(differentLanguage.enriched(withProvider: provider).displayTitle, "English")
        let subtitle = MediaTrack(id: 3, kind: .subtitle, displayTitle: "French", language: "fr")
        XCTAssertEqual(subtitle.enriched(withProvider: provider).displayTitle, "French")
    }

    func testSpecificAudioPreferenceOrdersRegionalMatchBeforeAnotherDub() {
        let tracks = [
            MediaTrack(id: 1, kind: .audio, displayTitle: "VFQ", language: "fr-CA"),
            MediaTrack(id: 2, kind: .audio, displayTitle: "VFF", language: "fr-FR"),
            MediaTrack(id: 3, kind: .audio, displayTitle: "Portuguese", language: "pt-BR")
        ]
        XCTAssertEqual(tracks.sortedByPreferredLanguage(["fr-FR"]).map(\.id), [2, 1, 3])
        XCTAssertEqual(tracks.sortedByPreferredLanguage(["fr"]).map(\.id), [1, 2, 3])
        XCTAssertEqual(LanguageMatch.normalized("zh-yue"), "zh")
        XCTAssertEqual(LanguageMatch.normalized("pt-BR"), "pt")
    }

    func testAudioLabelLeadsWithLanguageWhenTitleOmitsIt() {
        // Release-group/encoder titles ("[HR] 5.1 Channels (Doc_Ramen)") look
        // "rich" but carry no language, so the resolved language must lead instead
        // of the raw title being shown wholesale.
        XCTAssertEqual(
            TrackLabeling.audioLabel(
                displayTitle: "[HR] 5.1 Channels (Doc_Ramen)",
                language: "ja", codec: "opus", channels: 6, trackID: 1
            ),
            TrackLabel(base: .content("Japanese"), qualifiers: [.format("Opus 5.1")])
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(
                displayTitle: "[HR] 5.1 Channels (Doc_Ramen)",
                language: "en", codec: "opus", channels: 6, trackID: 2
            ),
            TrackLabel(base: .content("English"), qualifiers: [.format("Opus 5.1")])
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(
                displayTitle: "[HR] 5.1 Channels (Doc_Ramen)",
                language: "fr", codec: "opus", channels: 6, trackID: 3
            ),
            TrackLabel(base: .content("French"), qualifiers: [.format("Opus 5.1")])
        )
    }

    func testAudioLabelKeepsDescriptiveTitleThatNamesLanguage() {
        XCTAssertEqual(
            TrackLabeling.audioLabel(
                displayTitle: "Japanese Commentary", language: "ja", codec: "aac", channels: 2, trackID: 1
            ),
            TrackLabel(base: .content("Japanese Commentary"), qualifiers: [.format("AAC Stereo")])
        )
    }

    func testBareLanguageStillIncludesKnownAudioFormat() {
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "English", language: "en", codec: "opus", channels: 6,
                                    trackID: 1, locale: Locale(identifier: "en")),
            TrackLabel(base: .content("English"), qualifiers: [.format("Opus 5.1")])
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "English (Default)", language: "en", codec: "aac", channels: 2,
                                    trackID: 1, locale: Locale(identifier: "en")),
            TrackLabel(base: .content("English"), qualifiers: [.format("AAC Stereo")])
        )
    }

    func testRichAudioTitlesDoNotDuplicateFormatsOrCommentary() {
        for title in ["English Opus 5.1 Director's Mix", "English opus 5.1 Commentary"] {
            XCTAssertEqual(
                TrackLabeling.audioLabel(displayTitle: title, language: "en", codec: "opus", channels: 6,
                                        trackID: 1, locale: Locale(identifier: "en")),
                TrackLabel(base: .content(title))
            )
        }
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "English Commentary", language: "en", codec: "aac", channels: 2,
                                    isCommentary: true, trackID: 1, locale: Locale(identifier: "en")),
            TrackLabel(base: .content("English Commentary"), qualifiers: [.format("AAC Stereo")])
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "English EAC3 5.1 Custom", language: "en", codec: "ac3", channels: 6,
                                    trackID: 1, locale: Locale(identifier: "en")),
            TrackLabel(base: .content("English EAC3 5.1 Custom"), qualifiers: [.format("Dolby Digital 5.1")])
        )
    }

    func testAudioLabelReplacesGenericWithLanguage() {
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "Track 2", language: "fra", trackID: 2),
            TrackLabel(base: .content("French"))
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "Track 2", language: nil, trackID: 2),
            TrackLabel(base: .trackNumber(2))
        )
    }

    // MARK: audio format hint

    func testAudioFormatHintCombinesCodecAndChannels() {
        XCTAssertEqual(TrackLabeling.audioFormatHint(codec: "dts", channels: 8, isAtmos: false), "DTS 7.1")
        XCTAssertEqual(TrackLabeling.audioFormatHint(codec: "truehd", channels: 6, isAtmos: false), "Dolby TrueHD 5.1")
        XCTAssertEqual(TrackLabeling.audioFormatHint(codec: "ac3", channels: 2, isAtmos: false), "Dolby Digital Stereo")
        XCTAssertEqual(TrackLabeling.audioFormatHint(codec: "dca", channels: 6, isAtmos: false), "DTS 5.1")
    }

    func testAudioFormatHintAtmosOverridesChannels() {
        XCTAssertEqual(TrackLabeling.audioFormatHint(codec: "truehd", channels: 8, isAtmos: true), "Dolby TrueHD Atmos")
    }

    func testDetailedSourceProfilesKeepUnderlyingCodecWithoutInferringOutput() {
        let cases: [(String, String?, Bool, Bool, String)] = [
            ("ac3", nil, false, false, "Dolby Digital 7.1"),
            ("eac3", nil, false, false, "Dolby Digital+ 7.1"),
            ("eac3", "E-AC-3 JOC", false, false, "Dolby Digital+ Atmos"),
            ("eac3", nil, true, false, "Dolby Digital+ Atmos"),
            ("truehd", nil, false, false, "Dolby TrueHD 7.1"),
            ("truehd", "Dolby TrueHD + Dolby Atmos", false, false, "Dolby TrueHD Atmos"),
            ("dca", nil, false, false, "DTS 7.1"),
            ("dca", "DTS-HD HRA", false, false, "DTS-HD HRA 7.1"),
            ("dca", "MA", false, false, "DTS-HD MA 7.1"),
            ("DCA", "MA + DTS:X IMAX", false, false, "DTS-HD MA + DTS:X IMAX"),
            ("dts", "DTS-HD MA + DTS:X", false, false, "DTS-HD MA + DTS:X"),
            ("dca", "DTS-HD MA", false, true, "DTS-HD MA + DTS:X"),
            ("dts", nil, false, true, "DTS:X"),
            ("dts", "unrecognized", false, false, "DTS 7.1"),
            ("aac", "LC", false, false, "AAC 7.1"),
            ("pcm_s16le", nil, false, false, "PCM 7.1")
        ]
        for (codec, profile, atmos, dtsx, expected) in cases {
            XCTAssertEqual(TrackLabeling.audioFormatHint(
                codec: codec, channels: 8, isAtmos: atmos, profile: profile, isDTSX: dtsx
            ), expected)
        }
    }

    func testDetailedLabelsStayLanguageFirstAndDoNotDuplicateCompleteFormats() {
        let locale = Locale(identifier: "en")
        for title in ["English", "English Dolby TrueHD 7.1", "English Dolby Atmos", "English Dolby TrueHD + Dolby Atmos"] {
            XCTAssertEqual(TrackLabeling.audioLabel(
                displayTitle: title, language: "en", codec: "truehd",
                profile: "Dolby TrueHD + Dolby Atmos", channels: 8, trackID: 1, locale: locale
            ), TrackLabel(base: .content("English"), qualifiers: [.format("Dolby TrueHD Atmos")]))
        }
        XCTAssertEqual(TrackLabeling.audioLabel(
            displayTitle: "English DTS 7.1 Commentary", language: "en", codec: "dca",
            profile: "MA + DTS:X IMAX", channels: 8, isCommentary: true, trackID: 1, locale: locale
        ), TrackLabel(base: .content("English DTS 7.1 Commentary"), qualifiers: [.format("DTS-HD MA + DTS:X IMAX")]))
        XCTAssertEqual(TrackLabeling.audioLabel(
            displayTitle: "English DTS-HD MA + DTS:X IMAX Commentary", language: "en", codec: "dca",
            profile: "MA + DTS:X IMAX", channels: 8, isCommentary: true, trackID: 1, locale: locale
        ), TrackLabel(base: .content("English DTS-HD MA + DTS:X IMAX Commentary")))
        XCTAssertEqual(TrackLabeling.audioLabel(
            displayTitle: "English Dolby TrueHD + Dolby Atmos Commentary", language: "en", codec: "truehd",
            profile: "Dolby TrueHD + Dolby Atmos", channels: 8, isCommentary: true, trackID: 1, locale: locale
        ), TrackLabel(base: .content("English Dolby TrueHD + Dolby Atmos Commentary")))
    }

    func testProviderEnrichmentPreservesPerTrackProfileAndConfirmedDTSX() {
        let provider = MediaTrack(id: 3, kind: .audio, displayTitle: "English", codec: "dca",
                                  profile: "MA + DTS:X IMAX", channels: 8, isDTSX: true)
        var engine = MediaTrack(id: 3, kind: .audio, displayTitle: "Track 3", codec: "dca")
        XCTAssertEqual(engine.enriched(withProvider: provider).profile, provider.profile)
        XCTAssertTrue(engine.enriched(withProvider: provider).isDTSX)
        engine.profile = "DTS-HD MA"
        XCTAssertEqual(engine.enriched(withProvider: provider).profile, "DTS-HD MA")
    }

    func testAudioFormatHintPartialData() {
        XCTAssertEqual(TrackLabeling.audioFormatHint(codec: "eac3", channels: nil, isAtmos: false), "Dolby Digital+")
        XCTAssertEqual(TrackLabeling.audioFormatHint(codec: nil, channels: 6, isAtmos: false), "5.1")
        XCTAssertNil(TrackLabeling.audioFormatHint(codec: nil, channels: nil, isAtmos: false))
        XCTAssertNil(TrackLabeling.audioFormatHint(codec: nil, channels: 0, isAtmos: false))
    }

    func testAudioLabelAppendsFormatToGenericTrack() {
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "Track 1", language: nil, codec: "dts", channels: 8, trackID: 1),
            TrackLabel(base: .trackNumber(1), qualifiers: [.format("DTS 7.1")])
        )
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "Track 3", language: "eng", codec: "ac3", channels: 6, trackID: 3),
            TrackLabel(base: .content("English"), qualifiers: [.format("Dolby Digital 5.1")])
        )
    }

    func testAudioLabelAppendsCommentary() {
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "Track 4", language: "eng", codec: "ac3", channels: 2, isCommentary: true, trackID: 4),
            TrackLabel(base: .content("English"), qualifiers: [.format("Dolby Digital Stereo"), .commentary])
        )
    }

    /// Exercises the rare 9+ channel fallback (no known media file has ever hit
    /// this) together with format + commentary to pin the audio qualifier order:
    /// format hint, then channel count, then Commentary.
    func testAudioLabelQualifierOrderWithUnnamedChannelCount() {
        XCTAssertEqual(
            TrackLabeling.audioLabel(displayTitle: "Track 5", language: "eng", codec: "dts", channels: 10, isCommentary: true, trackID: 5),
            TrackLabel(base: .content("English"), qualifiers: [.format("DTS"), .channelCount(10), .commentary])
        )
    }

    func testSubtitleLabelUsesHearingImpairedFlag() {
        // No "SDH" in the title, but the container flag is set.
        XCTAssertEqual(
            TrackLabeling.subtitleLabel(displayTitle: "English", language: "eng", codec: "subrip",
                                        isForced: false, isImageBased: false,
                                        isHearingImpaired: true, trackID: 3),
            TrackLabel(base: .content("English"), qualifiers: [.hearingImpaired])
        )
    }

    // MARK: preferred-language ordering

    private func sub(_ id: Int, _ lang: String?) -> MediaTrack {
        MediaTrack(id: id, kind: .subtitle, displayTitle: "T\(id)", language: lang)
    }

    func testSortMovesPreferredLanguageFirstStably() {
        let tracks = [sub(0, "en"), sub(1, "fr"), sub(2, "es"), sub(3, "en")]
        let sorted = tracks.sortedByPreferredLanguage(["es"])
        XCTAssertEqual(sorted.map(\.id), [2, 0, 1, 3])
    }

    func testSortHonoursPriorityOrder() {
        let tracks = [sub(0, "en"), sub(1, "fr"), sub(2, "es")]
        let sorted = tracks.sortedByPreferredLanguage(["fr", "en"])
        XCTAssertEqual(sorted.map(\.id), [1, 0, 2])
    }

    func testSortWithNoPreferencesKeepsOrder() {
        let tracks = [sub(0, "en"), sub(1, "fr"), sub(2, "es")]
        XCTAssertEqual(tracks.sortedByPreferredLanguage([]).map(\.id), [0, 1, 2])
        XCTAssertEqual(tracks.sortedByPreferredLanguage([nil]).map(\.id), [0, 1, 2])
    }

    func testSortFoldsAlpha3PreferenceAgainstAlpha2Tracks() {
        let tracks = [sub(0, "en"), sub(1, "fr")]
        // Preferred given as 3-letter; tracks tagged 2-letter must still match.
        XCTAssertEqual(tracks.sortedByPreferredLanguage(["fra"]).map(\.id), [1, 0])
    }

    // MARK: provider enrichment

    func testEnrichFillsMissingLanguageFromProvider() {
        let engineTrack = MediaTrack(id: 8, kind: .subtitle, displayTitle: "Track 8", language: nil, codec: "pgssub")
        let provider = MediaTrack(id: 8, kind: .subtitle, displayTitle: "Spanish", language: "spa", codec: "pgssub")
        let merged = engineTrack.enriched(withProvider: provider)
        XCTAssertEqual(merged.language, "spa")
    }

    func testEnrichNeverOverwritesRealEngineLanguage() {
        let engineTrack = MediaTrack(id: 3, kind: .subtitle, displayTitle: "Track 3", language: "eng", codec: "subrip")
        let provider = MediaTrack(id: 3, kind: .subtitle, displayTitle: "Spanish", language: "spa")
        let merged = engineTrack.enriched(withProvider: provider)
        XCTAssertEqual(merged.language, "eng")
    }

    func testEnrichAdoptsMeaningfulProviderTitleOverGenericEngineTitle() {
        let engineTrack = MediaTrack(id: 4, kind: .audio, displayTitle: "Track 4", language: nil)
        let provider = MediaTrack(id: 4, kind: .audio, displayTitle: "Director's Commentary", language: nil)
        let merged = engineTrack.enriched(withProvider: provider)
        XCTAssertEqual(merged.displayTitle, "Director's Commentary")
    }

    func testEnrichKeepsEngineTitleWhenProviderTitleIsAlsoGeneric() {
        let engineTrack = MediaTrack(id: 5, kind: .subtitle, displayTitle: "Track 5", language: nil)
        let provider = MediaTrack(id: 5, kind: .subtitle, displayTitle: "Subtitle 5", language: nil)
        let merged = engineTrack.enriched(withProvider: provider)
        XCTAssertEqual(merged.displayTitle, "Track 5")
    }

    func testEnrichWithNoProviderMatchIsUnchanged() {
        let engineTrack = MediaTrack(id: 8, kind: .subtitle, displayTitle: "Track 8", language: nil, codec: "pgssub")
        let merged = engineTrack.enriched(withProvider: nil)
        XCTAssertEqual(merged.language, nil)
        XCTAssertEqual(merged.displayTitle, "Track 8")
    }
}
