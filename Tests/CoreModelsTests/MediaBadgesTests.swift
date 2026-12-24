import XCTest
@testable import CoreModels

final class MediaBadgesTests: XCTestCase {
    // MARK: Resolution

    func testResolutionBadge4K() {
        let meta = MediaSourceMetadata(video: .init(width: 3840, height: 2160))
        XCTAssertEqual(meta.resolutionBadge?.label, "4K")
    }

    func testResolutionBadge1080p() {
        let meta = MediaSourceMetadata(video: .init(width: 1920, height: 1080))
        XCTAssertEqual(meta.resolutionBadge?.label, "1080p")
    }

    func testResolutionBadge720p() {
        let meta = MediaSourceMetadata(video: .init(width: 1280, height: 720))
        XCTAssertEqual(meta.resolutionBadge?.label, "720p")
    }

    func testResolutionBadgeSD() {
        let meta = MediaSourceMetadata(video: .init(width: 720, height: 480))
        XCTAssertEqual(meta.resolutionBadge?.label, "SD")
    }

    func testResolutionInfersFromWidthWhenHeightMissing() {
        // 3840 wide, no height -> ~2160 lines -> 4K.
        let meta = MediaSourceMetadata(video: .init(width: 3840, height: nil))
        XCTAssertEqual(meta.resolutionBadge?.label, "4K")
    }

    func testResolutionNilWhenNoDimensions() {
        let meta = MediaSourceMetadata(video: .init())
        XCTAssertNil(meta.resolutionBadge)
    }

    func testLetterboxedCinemaWidthClassifiesByWidth() {
        // A 2.40:1 movie mastered at full-HD width is 1920×804; keying off the
        // cropped height alone would misread it as 720p.
        let meta = MediaSourceMetadata(video: .init(width: 1920, height: 804))
        XCTAssertEqual(meta.resolutionBadge?.label, "1080p")
    }

    func testUltrawide4KClassifiesByWidth() {
        // 3840×1600 (2.40:1 UHD) is 4K despite its 1600-line height.
        let meta = MediaSourceMetadata(video: .init(width: 3840, height: 1600))
        XCTAssertEqual(meta.resolutionBadge?.label, "4K")
    }

    // MARK: Video codec badge

    func testVideoCodecBadgeHEVC() {
        let meta = MediaSourceMetadata(video: .init(codec: "hevc"))
        XCTAssertEqual(meta.videoCodecBadge?.label, "HEVC")
        XCTAssertEqual(meta.videoCodecBadge?.style, .spec)
    }

    func testVideoCodecBadgeH264() {
        let meta = MediaSourceMetadata(video: .init(codec: "h264"))
        XCTAssertEqual(meta.videoCodecBadge?.label, "H.264")
    }

    func testVideoCodecBadgeNilWithoutCodec() {
        let meta = MediaSourceMetadata(video: .init(width: 1920, height: 1080))
        XCTAssertNil(meta.videoCodecBadge)
    }

    func testTechnicalBadgesOmitCodec() {
        let meta = MediaSourceMetadata(
            video: .init(codec: "hevc", width: 1920, height: 1080, videoRange: "HDR", videoRangeType: "HDR10"),
            audio: .init(codec: "eac3", profile: "Dolby Atmos")
        )
        // The video codec (HEVC) is intentionally excluded from the headline badge
        // row; it remains available via `videoCodecBadge` for the diagnostics overlay.
        XCTAssertEqual(meta.technicalBadges.map(\.label), ["1080p", "HDR10", "Dolby Digital+", "Dolby Atmos"])
    }

    func testTechnicalBadgeOrderSeparatesPictureAndAudio() {
        let meta = MediaSourceMetadata(
            video: .init(width: 3840, height: 2160, videoRangeType: "DOVIWithHDR10"),
            audio: .init(codec: "eac3", profile: "Dolby Digital+ Atmos", channels: 6, channelLayout: "5.1")
        )
        XCTAssertEqual(meta.technicalBadges.map(\.label),
                       ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"])
        XCTAssertEqual(meta.technicalBadges[1].detail, "HDR10")
    }

    // MARK: Dynamic range

    func testCombinedRangesAgreeAcrossDetailVersionAndCachedShareFacts() {
        let cases: [(String, [String])] = [
            ("DOVIWithHDR10Plus", ["Dolby Vision", "HDR10+"]),
            ("DOVIWithHDR10PLUS", ["Dolby Vision", "HDR10+"]),
            (" dovi_with_hdr10+ ", ["Dolby Vision", "HDR10+"]),
            ("DOVIWithHDR10", ["Dolby Vision", "HDR10"]),
            ("DOVIWithHLG", ["Dolby Vision", "HLG"]),
            ("DOVIWithSDR", ["Dolby Vision"]),
            ("DOVI", ["Dolby Vision"]),
            ("HDR10Plus", ["HDR10+"]),
            ("HDR10+", ["HDR10+"]),
            ("HDR10", ["HDR10"]),
            ("HLG", ["HLG"]),
            ("SDR", ["SDR"])
        ]
        for (token, expected) in cases {
            let metadata = MediaSourceMetadata(video: .init(videoRangeType: token))
            let version = MediaVersion(id: "file", videoRange: token)
            let item = MediaItem(id: "item", title: "Item", kind: .movie, mediaInfo: metadata)
            let share = ProbedStreamFacts(videoRangeType: token).applying()
            XCTAssertEqual(metadata.dynamicRangeBadges.map(\.label), expected, token)
            XCTAssertEqual(version.technicalBadges, item.technicalBadges, token)
            XCTAssertEqual(share.technicalBadges, item.technicalBadges, token)
            if expected.count == 2 {
                XCTAssertEqual(item.technicalBadges.count, 1, token)
                XCTAssertEqual(item.technicalBadges.first?.detail, expected.last, token)
                XCTAssertEqual(item.technicalBadges.first?.accessibilityText, expected.joined(separator: " "), token)
            }
            XCTAssertEqual(version.isHDR, token != "SDR", token)
            XCTAssertEqual(version.hdrLabel, token == "SDR" ? nil : expected.first, token)
        }
    }

    func testUnknownRangesDoNotAssertSDRAndExplicitFactsOutrankCoarseRange() {
        for token in ["", " ", "Unknown", "unrecognized"] {
            let metadata = MediaSourceMetadata(video: .init(videoRangeType: token))
            XCTAssertTrue(metadata.dynamicRangeBadges.isEmpty, token)
        }
        for (type, expected) in [
            ("DOVIWithHDR10Plus", ["Dolby Vision", "HDR10+"]),
            ("DOVIWithHLG", ["Dolby Vision", "HLG"]),
            ("HDR10Plus", ["HDR10+"]),
            ("HDR", ["HDR"]),
            ("HLG", ["HLG"])
        ] {
            let metadata = MediaSourceMetadata(video: .init(videoRange: "SDR", videoRangeType: type))
            XCTAssertEqual(metadata.dynamicRangeBadges.map(\.label), expected)
        }
    }

    func testTransferAndProfileHintsNeverInventDolbyVisionCompatibility() {
        for (transfer, expected) in [
            ("smpte2084", "HDR10"), ("smpte2094-40", "HDR10+"),
            ("arib-std-b67", "HLG"), ("bt709", "SDR")
        ] {
            let metadata = MediaSourceMetadata(video: .init(colorTransfer: transfer))
            XCTAssertEqual(metadata.dynamicRangeBadges.map(\.label), [expected])
        }
        for profile in [5, 7, 8] {
            let metadata = MediaSourceMetadata(video: .init(
                colorTransfer: "smpte2084", dolbyVisionProfile: profile
            ))
            XCTAssertEqual(metadata.dynamicRangeBadges.map(\.label), ["Dolby Vision"])
        }
        let plus = MediaSourceMetadata(video: .init(
            videoRangeType: "HDR10", colorTransfer: "smpte2094-40"
        ))
        XCTAssertEqual(plus.dynamicRangeBadges.map(\.label), ["HDR10+"])
    }

    func testSeriesSummaryPreservesRicherDolbyVisionCompatibilityInEitherOrder() {
        let combined = MediaSourceMetadata(video: .init(videoRangeType: "DOVIWithHDR10Plus"))
        let plain = MediaSourceMetadata(video: .init(videoRangeType: "DOVI"))
        for sources in [[combined, plain], [plain, combined]] {
            XCTAssertEqual(MediaSourceMetadata.representativeTechnicalBadges(from: sources), [
                MediaBadge("Dolby Vision", style: .dolby, detail: "HDR10+")
            ])
        }
    }

    func testResolutionTiersMatchVersionsAndKeep8K() {
        for (width, height, label) in [
            (7680, 3200, "8K"), (7680, 4320, "8K"),
            (3840, 1600, "4K"), (2560, 1080, "1440p"),
            (1920, 804, "1080p"), (1280, 540, "720p"), (720, 480, "SD")
        ] {
            let metadata = MediaSourceMetadata(video: .init(width: width, height: height))
            let version = MediaVersion(id: "file", width: width, height: height)
            XCTAssertEqual(metadata.resolutionBadge?.label, label)
            XCTAssertEqual(version.resolutionLabel, label)
            XCTAssertEqual(version.technicalBadges, metadata.technicalBadges)
        }
        let best = MediaSourceMetadata.representativeTechnicalBadges(from: [
            .init(video: .init(height: 2160)), .init(video: .init(height: 4320))
        ])
        XCTAssertEqual(best.first?.label, "8K")
    }

    func testDolbyVisionFromRangeType() {
        let meta = MediaSourceMetadata(video: .init(videoRangeType: "DOVIWithHDR10"))
        // DoVi with an HDR10 base layer advertises both badges (Plex "DoVi/HDR10").
        XCTAssertEqual(meta.dynamicRangeBadges.map(\.label), ["Dolby Vision", "HDR10"])
        XCTAssertEqual(meta.dynamicRangeBadges.first?.style, .dolby)
        XCTAssertEqual(meta.dynamicRangeBadges.last?.style, .hdr)
    }

    func testPureDolbyVisionHasNoHDR10Badge() {
        // Profile 5 DoVi has no HDR10 fallback, so it shows Dolby Vision alone.
        let meta = MediaSourceMetadata(video: .init(videoRangeType: "DOVI"))
        XCTAssertEqual(meta.dynamicRangeBadges.map(\.label), ["Dolby Vision"])
    }

    func testHDR10Plus() {
        let meta = MediaSourceMetadata(video: .init(videoRangeType: "HDR10Plus"))
        XCTAssertEqual(meta.dynamicRangeBadges.map(\.label), ["HDR10+"])
    }

    func testHDR10() {
        let meta = MediaSourceMetadata(video: .init(videoRange: "HDR", videoRangeType: "HDR10"))
        XCTAssertEqual(meta.dynamicRangeBadges.map(\.label), ["HDR10"])
    }

    func testHLG() {
        let meta = MediaSourceMetadata(video: .init(videoRangeType: "HLG"))
        XCTAssertEqual(meta.dynamicRangeBadges.map(\.label), ["HLG"])
    }

    func testGenericHDRFromCoarseRange() {
        let meta = MediaSourceMetadata(video: .init(videoRange: "HDR"))
        XCTAssertEqual(meta.dynamicRangeBadges.map(\.label), ["HDR"])
    }

    func testSDRBadgeFromExplicitToken() {
        // Jellyfin reports an explicit SDR range token.
        let meta = MediaSourceMetadata(video: .init(videoRange: "SDR"))
        XCTAssertEqual(meta.dynamicRangeBadges.map(\.label), ["SDR"])
        XCTAssertEqual(meta.dynamicRangeBadges.first?.style, .sdr)
    }

    func testNoDynamicRangeBadgeWhenOnlyDimensionsKnown() {
        // Plex's coarse media-level fallback knows the resolution but has no
        // way to confirm the dynamic range — the trimmed children response can
        // strip the HDR display-title hint without meaning the content is SDR.
        // Stay silent rather than asserting a wrong "SDR" pill on a real
        // DoVi/HDR episode.
        let meta = MediaSourceMetadata(video: .init(width: 1920, height: 1080))
        XCTAssertTrue(meta.dynamicRangeBadges.isEmpty)
    }

    func testNoDynamicRangeBadgeWhenStreamHasNothingToClassify() {
        // A bare codec with no dimensions or range token stays unbadged rather
        // than asserting SDR on no evidence.
        let meta = MediaSourceMetadata(video: .init(codec: "h264"))
        XCTAssertTrue(meta.dynamicRangeBadges.isEmpty)
    }

    func testProbedHDR10PlusOnDolbyVisionChangesOnlyTheLabel() throws {
        let probe = ProbedStreamFacts(videoRangeType: "DOVI", carriesHDR10PlusMetadata: true)
        let withoutHDR10Plus = ProbedStreamFacts(videoRangeType: "DOVI")
        for video in [
            MediaSourceMetadata.VideoStream(videoRangeType: "DOVI", dolbyVisionProfile: 5),
            .init(videoRange: "HDR", videoRangeType: "DOVI", dolbyVisionProfile: 7),
            .init(videoRangeType: "DOVIWithEL", dolbyVisionProfile: 7),
            .init(videoRangeType: "DOVIWithHDR10", colorTransfer: "smpte2084", dolbyVisionProfile: 8),
            .init(videoRangeType: "DOVIWithHDR10"),
            .init(dolbyVisionProfile: 8)
        ] {
            let source = MediaSourceMetadata(video: video)
            let labelled = probe.applying(to: source)
            let name = "\(video.videoRangeType ?? "-") P\(video.dolbyVisionProfile ?? 0)"
            XCTAssertEqual(labelled.dynamicRangeBadges.map(\.label), ["Dolby Vision", "HDR10+"], name)
            XCTAssertEqual(labelled.technicalBadges.first?.accessibilityText, "Dolby Vision HDR10+", name)
            // Without the label fact the metadata is exactly what the same probe gave before,
            // so routing, direct-play and capability checks see no difference.
            var stripped = labelled
            stripped.video?.carriesHDR10PlusMetadata = nil
            XCTAssertEqual(stripped, withoutHDR10Plus.applying(to: source), name)
            XCTAssertEqual(labelled.video?.videoRange, video.videoRange, name)
            XCTAssertEqual(labelled.video?.videoRangeType, video.videoRangeType, name)
            XCTAssertEqual(labelled.video?.dolbyVisionProfile, video.dolbyVisionProfile, name)
            XCTAssertEqual(SourceDynamicRange.providerHint(from: labelled), .dolbyVision, name)
            XCTAssertEqual(
                EffectiveDynamicRange.native(metadata: labelled),
                .native(metadata: withoutHDR10Plus.applying(to: source)), name)
            XCTAssertEqual(
                SupplementalStreamProbeRequirements.missingNetworkFileFacts(in: labelled),
                .missingNetworkFileFacts(in: withoutHDR10Plus.applying(to: source)), name)
        }
    }

    func testProbedHDR10PlusNeedsDolbyVisionAndAPQPicture() {
        let probe = ProbedStreamFacts(carriesHDR10PlusMetadata: true)
        for (type, labels) in [
            ("DOVIWithHLG", ["Dolby Vision", "HLG"]), ("DOVIWithSDR", ["Dolby Vision"]),
            ("HDR10", ["HDR10"]), ("SDR", ["SDR"])
        ] {
            let source = MediaSourceMetadata(video: .init(videoRangeType: type))
            XCTAssertEqual(probe.applying(to: source).dynamicRangeBadges.map(\.label), labels, type)
        }
        let audioOnly = MediaSourceMetadata(audio: .init(codec: "aac"))
        XCTAssertEqual(probe.applying(to: audioOnly), audioOnly)
        let dolbyVision = MediaSourceMetadata(video: .init(videoRangeType: "DOVI"))
        XCTAssertEqual(
            ProbedStreamFacts(videoRangeType: "DOVI").applying(to: dolbyVision).dynamicRangeBadges.map(\.label),
            ["Dolby Vision"])
    }

    func testProbedHDR10PlusReachesTheSelectedVersionAndOlderMetadataStillDecodes() throws {
        let item = MediaItem(
            id: "dv", title: "DV", kind: .movie,
            versions: [.init(id: "movie.mkv", videoRange: "DOVI"), .init(id: "other.mkv", videoRange: "DOVI")])
        let enriched = item.applyingSupplementalStreamFacts(
            .init(videoRangeType: "DOVI", carriesHDR10PlusMetadata: true))
        XCTAssertEqual(enriched.versions.map(\.videoRange), ["DOVI", "DOVI"])
        XCTAssertEqual(enriched.versions[0].technicalBadges.first?.detail, "HDR10+")
        XCTAssertNil(enriched.versions[1].technicalBadges.first?.detail)

        let old = Data(#"{"videoRangeType":"DOVIWithHDR10","dolbyVisionProfile":8}"#.utf8)
        let decoded = try JSONDecoder().decode(MediaSourceMetadata.VideoStream.self, from: old)
        XCTAssertNil(decoded.carriesHDR10PlusMetadata)
        XCTAssertEqual(decoded, .init(videoRangeType: "DOVIWithHDR10", dolbyVisionProfile: 8))
        var labelled = decoded
        labelled.carriesHDR10PlusMetadata = true
        XCTAssertEqual(
            try JSONDecoder().decode(
                MediaSourceMetadata.VideoStream.self, from: JSONEncoder().encode(labelled)),
            labelled)
    }

    // MARK: Audio

    func testAudioCodecAliasesAndExplicitSpatialProfiles() {
        for (codec, profile, labels) in [
            ("ec-3", "JOC", ["Dolby Digital+", "Dolby Atmos"]),
            ("eac3", "Dolby Digital Plus with Dolby Atmos", ["Dolby Digital+", "Dolby Atmos"]),
            ("ac-3", "", ["Dolby Digital"]),
            ("mlp", "Atmos", ["Dolby TrueHD", "Dolby Atmos"]),
            ("dca", "DTS-HD MA / DTS-X", ["DTS-HD MA", "DTS:X"]),
            ("dts-hd", "DTS:X", ["DTS-HD", "DTS:X"]),
            ("dts", "DTS-HD HRA", ["DTS-HD"]),
            ("dts", "HRA", ["DTS-HD"]),
            ("dts", "MA", ["DTS-HD MA"]),
            ("dca", "DTS-HD Master Audio", ["DTS-HD MA"]),
            ("dts-hd", "MA", ["DTS-HD MA"]),
            ("dts-hd ma", "", ["DTS-HD MA"]),
            ("dca-ma", "", ["DTS-HD MA"]),
            // Negative cases: nothing says Master Audio.
            ("dts-hd", "", ["DTS-HD"]),
            ("dtshd", "", ["DTS-HD"]),
            ("dts", "DTS-HD", ["DTS-HD"]),
            ("dts", "Main", ["DTS"]),
            ("dts", "Director's Master", ["DTS"]),
            ("dts", "", ["DTS"])
        ] {
            let metadata = MediaSourceMetadata(audio: .init(codec: codec, profile: profile, channels: 6))
            XCTAssertEqual(metadata.audioBadges.map(\.label), labels, "\(codec) \(profile)")
            XCTAssertEqual(metadata.audioBadges.first?.detail, "5.1")
            if labels.count > 1 { XCTAssertNil(metadata.audioBadges.last?.detail) }
        }
        for codec in ["aac", "alac", "opus", "mp3", "ac4", "pcm_mulaw"] {
            let version = MediaVersion(id: "file", audioCodec: codec, audioChannels: 2)
            XCTAssertTrue(version.technicalBadges.isEmpty, "Stereo codecs are detail facts, not headline badges.")
            XCTAssertNotNil(version.audioFormatLabel, codec)
        }
        XCTAssertEqual(PlaybackDiagnostics.friendlyAudioName(codec: "ec-3", profile: "JOC"), "Dolby Atmos")
        XCTAssertEqual(MediaSourceMetadata.audioBadges(codec: "aac", profile: "JOC", channels: nil), [])
    }

    func testAtmosKeepsItsCodecAndAttachesKnownChannelsToThatCodec() {
        let meta = MediaSourceMetadata(audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 8, channelLayout: "7.1"))
        XCTAssertEqual(meta.audioBadges.map(\.label), ["Dolby Digital+", "Dolby Atmos"])
        XCTAssertEqual(meta.audioBadges.first?.style, .dolby)
        XCTAssertEqual(meta.audioBadges.first?.detail, "7.1")
        XCTAssertNil(meta.audioBadges.last?.detail)
    }

    func testDTSXHeadline() {
        let meta = MediaSourceMetadata(audio: .init(codec: "dts", profile: "DTS:X", channels: 8))
        XCTAssertEqual(meta.audioBadges.map(\.label), ["DTS", "DTS:X"])
        XCTAssertEqual(meta.audioBadges.first?.detail, "7.1")
    }

    func testDolbyDigitalPlusWithSurroundChannel() {
        let meta = MediaSourceMetadata(audio: .init(codec: "eac3", profile: nil, channels: 6, channelLayout: "5.1"))
        XCTAssertEqual(meta.audioBadges.map(\.label), ["Dolby Digital+"])
        XCTAssertEqual(meta.audioBadges.first?.detail, "5.1")
    }

    func testStereoProducesNoChannelBadge() {
        let meta = MediaSourceMetadata(audio: .init(codec: "aac", channels: 2, channelLayout: "stereo"))
        XCTAssertTrue(meta.audioBadges.isEmpty)
    }

    func testSevenChannelsReadSixPointOne() {
        for (channels, layout, detail) in [
            (7, nil, "6.1"), (7, "6.1", "6.1"), (7, "6.1(back)", "6.1"), (nil, "6.1", "6.1"),
            (8, nil, "7.1"), (8, "7.1", "7.1"), (6, nil, "5.1"), (6, "5.1(side)", "5.1"), (2, "stereo", nil)
        ] as [(Int?, String?, String?)] {
            let audio = MediaSourceMetadata(audio: .init(codec: "truehd", channels: channels, channelLayout: layout))
            XCTAssertEqual(audio.audioBadges.map(\.detail), [detail], "\(channels ?? 0) \(layout ?? "")")
        }
        XCTAssertEqual(MediaVersion(id: "v", audioChannels: 7).audioLabel, "6.1")
    }

    func testRepresentativeAudioRanksSixPointOneBetweenFiveAndSevenPointOne() {
        func source(_ channels: Int) -> MediaSourceMetadata {
            .init(audio: .init(codec: "truehd", channels: channels))
        }
        for (sources, detail) in [([source(6), source(7)], "6.1"), ([source(8), source(7)], "7.1")] {
            for order in [sources, sources.reversed()] {
                let badges = MediaSourceMetadata.representativeTechnicalBadges(from: order)
                XCTAssertEqual(badges.map(\.detail), [detail])
            }
        }
    }

    func testRepresentativeAudioPrefersMasterAudioOverOtherDTSHD() {
        let master = MediaSourceMetadata(audio: .init(codec: "dts", profile: "DTS-HD MA", channels: 6))
        let highResolution = MediaSourceMetadata(audio: .init(codec: "dts", profile: "DTS-HD HRA", channels: 8))
        let trueHD = MediaSourceMetadata(audio: .init(codec: "truehd", channels: 6))
        for (sources, label) in [([master, highResolution], "DTS-HD MA"), ([master, trueHD], "Dolby TrueHD")] {
            for order in [sources, sources.reversed()] {
                let badges = MediaSourceMetadata.representativeTechnicalBadges(from: order)
                XCTAssertEqual(badges.map(\.label), [label])
            }
        }
    }

    func testLosslessFLACAndPCMAreNamed() {
        for (codec, name) in [("flac", "FLAC"), ("pcm", "PCM"), ("lpcm", "PCM"),
                              ("pcm_s24le", "PCM"), ("pcm_bluray", "PCM"), ("pcm_s32be", "PCM")] {
            for (channels, layout) in [(1, nil), (2, nil), (6, "5.1"), (7, "6.1"), (8, "7.1")] as [(Int, String?)] {
                let badges = MediaSourceMetadata(audio: .init(codec: codec, channels: channels)).audioBadges
                XCTAssertEqual(badges, [MediaBadge(name, style: .audio, detail: layout)], "\(codec) \(channels)")
            }
        }
        // Negative cases: these keep only a surround layout.
        for codec in ["aac", "alac", "opus", "mp3", "ac4", "pcm_alaw"] {
            let badges = MediaSourceMetadata(audio: .init(codec: codec, channels: 6)).audioBadges
            XCTAssertEqual(badges, [MediaBadge("5.1", style: .audio)], codec)
        }
    }

    /// The detail Quality line, the download sheet and the Mac information panel print this label.
    func testTextSummariesKeepTheFLACAndPCMLayout() {
        for (codec, channels, label) in [
            ("flac", 8, "FLAC 7.1"), ("flac", 7, "FLAC 6.1"), ("flac", 6, "FLAC 5.1"),
            ("flac", 2, "FLAC Stereo"), ("flac", 1, "FLAC"),
            ("pcm_s24le", 6, "PCM 5.1"), ("pcm", 2, "PCM Stereo")
        ] {
            let version = MediaVersion(
                id: "v", sourceMetadata: .init(audio: .init(codec: codec, channels: channels))
            )
            XCTAssertEqual(version.audioLabel, label)
        }
        // Negative cases: a named format still reads without its layout.
        for (codec, profile, label) in [
            ("truehd", "Atmos", "Dolby Atmos"), ("eac3", nil, "Dolby Digital+"),
            ("dts", "DTS-HD MA", "DTS-HD MA")
        ] as [(String, String?, String)] {
            let version = MediaVersion(
                id: "v", sourceMetadata: .init(audio: .init(codec: codec, profile: profile, channels: 8))
            )
            XCTAssertEqual(version.audioLabel, label)
        }
    }

    func testRepresentativeAudioRanksLosslessPCMBelowTheHeadlineFormats() {
        func source(_ codec: String, _ profile: String? = nil, _ channels: Int) -> MediaSourceMetadata {
            .init(audio: .init(codec: codec, profile: profile, channels: channels))
        }
        let surround = source("flac", nil, 8)
        for (other, expected) in [
            (source("eac3", "Atmos", 6), ["Dolby Digital+", "Dolby Atmos"]),
            (source("dts", "DTS:X", 6), ["DTS", "DTS:X"]),
            (source("truehd", nil, 6), ["Dolby TrueHD"]),
            (source("dts", "DTS-HD MA", 6), ["DTS-HD MA"]),
            (source("dts", "DTS-HD HRA", 8), ["FLAC"]),
            (source("eac3", nil, 8), ["FLAC"])
        ] {
            for order in [[surround, other], [other, surround]] {
                let badges = MediaSourceMetadata.representativeTechnicalBadges(from: order)
                XCTAssertEqual(badges.map(\.label), expected)
            }
        }
        // Stereo FLAC yields to any surround track and any named format, but beats no badge.
        let stereo = source("flac", nil, 2)
        for (other, expected) in [
            (source("aac", nil, 6), ["5.1"]),
            (source("ac3", nil, 2), ["Dolby Digital"]),
            (source("aac", nil, 2), ["FLAC"])
        ] {
            for order in [[stereo, other], [other, stereo]] {
                let badges = MediaSourceMetadata.representativeTechnicalBadges(from: order)
                XCTAssertEqual(badges.map(\.label), expected)
            }
        }
    }

    func testSurroundFromChannelCountWhenNoLayout() {
        let meta = MediaSourceMetadata(audio: .init(codec: "aac", channels: 6))
        XCTAssertEqual(meta.audioBadges.map(\.label), ["5.1"])
    }

    // MARK: Combined technical badges + gating

    func testTechnicalBadgesOrder() {
        let meta = MediaSourceMetadata(
            video: .init(width: 3840, height: 2160, videoRangeType: "DOVI"),
            audio: .init(codec: "eac3", profile: "Dolby Atmos")
        )
        XCTAssertEqual(meta.technicalBadges.map(\.label), ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"])
    }

    func testTechnicalBadgesGatedToPlayableKinds() {
        let meta = MediaSourceMetadata(video: .init(width: 3840, height: 2160, videoRange: "SDR"))
        let movie = MediaItem(id: "1", title: "M", kind: .movie, mediaInfo: meta)
        XCTAssertEqual(movie.technicalBadges.map(\.label), ["4K", "SDR"])

        let series = MediaItem(id: "2", title: "S", kind: .series, mediaInfo: meta)
        XCTAssertTrue(series.technicalBadges.isEmpty)
    }

    // MARK: Representative (series ← episodes) aggregation

    func testRepresentativeBadgesPicksBestOfEachCategory() {
        let episodes = [
            // 1080p SDR stereo.
            MediaItem(id: "1", title: "E1", kind: .episode,
                      mediaInfo: .init(video: .init(width: 1920, height: 1080),
                                       audio: .init(codec: "aac", channels: 2))),
            // 4K Dolby Vision, Dolby Digital+ 5.1.
            MediaItem(id: "2", title: "E2", kind: .episode,
                      mediaInfo: .init(video: .init(width: 3840, height: 2160, videoRangeType: "DOVI"),
                                       audio: .init(codec: "eac3", channels: 6, channelLayout: "5.1"))),
            // 1080p HDR10, Dolby Atmos.
            MediaItem(id: "3", title: "E3", kind: .episode,
                      mediaInfo: .init(video: .init(width: 1920, height: 1080, videoRange: "HDR", videoRangeType: "HDR10"),
                                       audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 8))),
        ]
        XCTAssertEqual(episodes.representativeTechnicalBadges.map(\.label),
                       ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"])
        XCTAssertEqual(episodes.representativeTechnicalBadges.first(where: { $0.label == "Dolby Digital+" })?.detail, "7.1")
    }

    func testRepresentativeBadgesAddSurroundWhenFormatDoesNotImplyIt() {
        let episodes = [
            MediaItem(id: "1", title: "E1", kind: .episode,
                      mediaInfo: .init(video: .init(width: 1920, height: 1080, videoRange: "SDR"),
                                       audio: .init(codec: "eac3", channels: 6, channelLayout: "5.1"))),
            MediaItem(id: "2", title: "E2", kind: .episode,
                      mediaInfo: .init(audio: .init(codec: "eac3", channels: 8, channelLayout: "7.1"))),
        ]
        let badges = episodes.representativeTechnicalBadges
        XCTAssertEqual(badges.map(\.label), ["1080p", "SDR", "Dolby Digital+"])
        XCTAssertEqual(badges.first(where: { $0.label == "Dolby Digital+" })?.detail, "7.1")
    }

    func testRepresentativeBadgesGroupPictureBeforeAudio() {
        let episodes = [
            MediaItem(id: "1", title: "E1", kind: .episode,
                      mediaInfo: .init(video: .init(width: 1920, height: 1080),
                                       audio: .init(codec: "aac", channels: 2))),
            MediaItem(id: "2", title: "E2", kind: .episode,
                      mediaInfo: .init(video: .init(width: 3840, height: 2160, videoRangeType: "DOVIWithHDR10"),
                                       audio: .init(codec: "eac3", profile: "Dolby Digital+ Atmos", channels: 6))),
        ]
        XCTAssertEqual(episodes.representativeTechnicalBadges.map(\.label),
                       ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"])
        XCTAssertEqual(episodes.representativeTechnicalBadges[1].detail, "HDR10")
    }

    func testRepresentativeAudioDoesNotBorrowAnotherSourcesChannelsOrCodec() {
        let sources = [
            MediaSourceMetadata(audio: .init(codec: "truehd", profile: "Atmos", channels: 6)),
            MediaSourceMetadata(audio: .init(codec: "dts", profile: "DTS-HD MA", channels: 8))
        ]
        let audio = MediaSourceMetadata.representativeTechnicalBadges(from: sources).filter(\.isAudio)
        XCTAssertEqual(audio, [
            MediaBadge("Dolby TrueHD", style: .dolby, detail: "5.1"),
            MediaBadge("Dolby Atmos", style: .dolby)
        ])
    }

    func testUnknownCodecAndChannelsDoNotInventAnAtmosCarrier() {
        let badges = MediaSourceMetadata(audio: .init(profile: "Atmos")).audioBadges
        XCTAssertEqual(badges, [MediaBadge("Dolby Atmos", style: .dolby)])
    }

    func testTrueHDChannelsRemainAttachedWithoutSpatialMetadata() {
        let badges = MediaSourceMetadata(audio: .init(codec: "truehd", channels: 8)).audioBadges
        XCTAssertEqual(badges, [MediaBadge("Dolby TrueHD", style: .dolby, detail: "7.1")])
    }

    func testPictureAndAudioTreatmentsAreIndependentOfBrand() {
        XCTAssertFalse(MediaBadge("Dolby Vision", style: .dolby).isAudio)
        XCTAssertTrue(MediaBadge("Dolby Atmos", style: .dolby).isAudio)
        XCTAssertTrue(MediaBadge("DTS:X", style: .dts).isAudio)
        XCTAssertTrue(MediaBadge("5.1", style: .audio).isAudio)
        XCTAssertFalse(MediaBadge("HDR10+", style: .hdr).isAudio)
    }

    func testFilenameClaimsDoNotInventFormats() {
        let metadata = MediaSourceMetadata(
            fileName: "Movie.DV.HDR10+.DTS-X.mkv",
            video: .init(videoRangeType: "HDR10"),
            audio: .init(codec: "eac3", channels: 6)
        )
        XCTAssertEqual(metadata.technicalBadges.map(\.label), ["HDR10", "Dolby Digital+"])
    }

    func testRepresentativeBadgesEmptyWhenNoMediaInfo() {
        let episodes = [
            MediaItem(id: "1", title: "E1", kind: .episode),
            MediaItem(id: "2", title: "E2", kind: .episode),
        ]
        XCTAssertTrue(episodes.representativeTechnicalBadges.isEmpty)
    }

    // MARK: Rating badge

    func testRatingBadgeFromOfficialRating() {
        let item = MediaItem(id: "1", title: "M", kind: .movie, officialRating: "TV-14")
        XCTAssertEqual(item.ratingBadge?.label, "TV-14")
        XCTAssertEqual(item.ratingBadge?.style, .rating)
    }

    func testRatingBadgeNilWhenBlank() {
        let item = MediaItem(id: "1", title: "M", kind: .movie, officialRating: "   ")
        XCTAssertNil(item.ratingBadge)
    }

    // MARK: Metadata line

    func testMetadataComponentsOrderAndGenreCap() {
        let item = MediaItem(
            id: "1",
            title: "M",
            kind: .movie,
            productionYear: 2010,
            genres: ["Action", "Adventure", "Science Fiction", "Thriller"],
            runtime: 8880 // 2h 28m
        )
        XCTAssertEqual(item.metadataComponents(), ["2010", "2h 28m", "Action", "Adventure", "Sci-Fi"])
    }

    func testGenreDisplayFormatterCanonicalizesSciFiAliasesAndDeduplicates() {
        XCTAssertEqual(
            GenreDisplayFormatter.displayNames(
                for: [
                    "Science Fiction",
                    "Sci-Fi",
                    "Sci Fi",
                    "SciFi",
                    "Sci-Fiction",
                    "Science Fiction and Fantasy",
                    "Fantasy",
                    "Drama"
                ]
            ),
            ["Sci-Fi & Fantasy", "Drama"]
        )
    }

    // MARK: Card runtime text

    func testCardRuntimeTextShowsOverallRuntimeWhenNotInProgress() {
        let item = MediaItem(id: "1", title: "Movie", kind: .movie, runtime: 5400)
        XCTAssertEqual(item.cardRuntimeText, "1h 30m")
        XCTAssertFalse(item.cardRuntimeIsRemaining)
    }

    func testCardRuntimeTextShowsRemainingWhenResumePositionExists() {
        let item = MediaItem(
            id: "1",
            title: "Movie",
            kind: .movie,
            runtime: 7200,
            resumePosition: 1800
        )
        XCTAssertEqual(item.cardRuntimeText, "1h 30m")
        XCTAssertTrue(item.cardRuntimeIsRemaining)
    }

    func testCardRuntimeTextShowsRemainingWhenOnlyPercentageExists() {
        let item = MediaItem(
            id: "1",
            title: "Episode",
            kind: .episode,
            runtime: 1800,
            playedPercentage: 0.5
        )
        XCTAssertEqual(item.cardRuntimeText, "15m")
        XCTAssertTrue(item.cardRuntimeIsRemaining)
    }

    /// A saved resume point outranks having seen the title before, matching how
    /// the progress bar already behaves (`testProgressTakesPriorityOverWatchedBadge`).
    /// The two disagreed: the bar treated progress as the stronger fact, the label
    /// treated "watched" as the stronger one, so a rewatch drew a part-filled bar
    /// beside its full runtime.
    ///
    /// The risk this accepts: a server can leave a stale position behind on a title
    /// marked watched, and that now reads as remaining time. Nothing on the item
    /// distinguishes a stale position from a genuine restart — but a viewer who has
    /// actually started again is the far commoner case, and the row exists to tell
    /// them where they are.
    func testCardRuntimeTextPrefersRemainingOverWatchedWhenAResumePointExists() {
        let item = MediaItem(
            id: "1",
            title: "Movie",
            kind: .movie,
            runtime: 7200,
            resumePosition: 1800,
            isPlayed: true
        )
        XCTAssertEqual(item.cardRuntimeText, "1h 30m")
        XCTAssertTrue(item.cardRuntimeIsRemaining)
    }

    /// Without a resume point, "watched" stands: the percentage of 1 such a title
    /// reports describes the previous viewing, not a current one.
    func testCardRuntimeTextUsesOverallWhenWatchedWithNoResumePoint() {
        let item = MediaItem(
            id: "1",
            title: "Movie",
            kind: .movie,
            runtime: 7200,
            playedPercentage: 1,
            isPlayed: true
        )
        XCTAssertEqual(item.cardRuntimeText, "2h")
        XCTAssertFalse(item.cardRuntimeIsRemaining)
    }

    func testCardRuntimeTextNilForUnsupportedKinds() {
        let item = MediaItem(id: "1", title: "Library", kind: .folder, runtime: 3600)
        XCTAssertNil(item.cardRuntimeText)
    }

    // MARK: Resume affordance (drives hero + detail Play/Resume button)

    func testExactRemainingMinuteDoesNotRoundUpAgain() {
        var item = MediaItem(id: "film", title: "North Shore", kind: .movie, runtime: 5400, resumePosition: 3600)
        XCTAssertEqual(item.resumeRemainingText, "30m")
        XCTAssertEqual(item.cardRuntimeText, "30m")
        item.resumePosition = 3599.9
        XCTAssertEqual(item.resumeRemainingText, "31m")
        item.resumePosition = nil
        item.playedPercentage = 2.0 / 3
        XCTAssertEqual(item.cardRuntimeText, "30m")
    }

    func testBriefPlaysLookUnstartedUntilTheExactContinueWatchingThreshold() {
        let durations: [TimeInterval?] = [nil, 30, 120, 600, 1200, 3600, 7200]
        for kind in [MediaItemKind.movie, .episode, .video] {
            for runtime in durations {
                let minimum = ContinueWatchingPolicy.minimumResumePosition(duration: runtime)
                for position in [2, minimum - 0.001, minimum, minimum + 0.001] {
                    let item = MediaItem(
                        id: "brief", title: "Brief", kind: kind, runtime: runtime,
                        resumePosition: position, playedPercentage: runtime.map { position / $0 }
                    )
                    let visible = position >= minimum
                    XCTAssertEqual(item.hasVisiblePlaybackProgress, visible)
                    XCTAssertEqual(ContinueWatchingPolicy.admits(item), visible)
                    XCTAssertEqual(item.resumeProgressFraction != nil, visible && runtime != nil)
                    XCTAssertEqual(item.resumeRemainingText != nil, visible && runtime != nil)
                    if kind != .video {
                        XCTAssertEqual(item.cardRuntimeIsRemaining, visible && runtime != nil)
                        if !visible {
                            XCTAssertEqual(item.cardRuntimeText, runtime?.runtimeBadgeText)
                        }
                    }
                    XCTAssertEqual(item.resumePosition, position, "Presentation must not discard saved resume")
                    XCTAssertEqual(item.playedPercentage, runtime.map { position / $0 })
                    XCTAssertFalse(item.isPlayed)
                }
            }
        }
    }

    func testBriefPositionOutranksAStalePercentageWithoutChangingWatchedHistory() {
        for played in [false, true] {
            let item = MediaItem(
                id: "brief", title: "Brief", kind: .movie, runtime: 7200,
                resumePosition: 2, playedPercentage: 0.5, isPlayed: played
            )
            XCTAssertFalse(item.hasVisiblePlaybackProgress)
            XCTAssertNil(item.resumeProgressFraction)
            XCTAssertNil(item.resumeRemainingText)
            XCTAssertFalse(item.cardRuntimeIsRemaining)
            XCTAssertEqual(item.cardRuntimeText, "2h")
            XCTAssertEqual(item.isPlayed, played)
            XCTAssertEqual(item.resumePosition, 2)
        }
    }

    func testPercentageOnlyProgressUsesKnownDurationWithoutGuessingMissingTime() {
        for percentage in [0.001, 59.0 / 3600, 60.0 / 3600, 0.5] {
            let item = MediaItem(
                id: "percentage", title: "Percentage", kind: .episode,
                runtime: 3600, playedPercentage: percentage
            )
            XCTAssertEqual(item.resumeProgressFraction != nil, percentage >= 60.0 / 3600)
        }
        let unknownDuration = MediaItem(
            id: "unknown", title: "Unknown", kind: .movie, playedPercentage: 0.02
        )
        XCTAssertEqual(unknownDuration.resumeProgressFraction, 0.02)
        XCTAssertNil(unknownDuration.resumeRemainingText)
    }

    func testContainerCompletionFractionsDoNotUseThePlaybackTimeThreshold() {
        for kind in [MediaItemKind.series, .season] {
            let item = MediaItem(
                id: "container", title: "Container", kind: kind,
                runtime: 120, playedPercentage: 0.02
            )
            XCTAssertEqual(item.resumeProgressFraction, 0.02)
            XCTAssertTrue(item.hasVisiblePlaybackProgress)
        }
    }

    func testResumeProgressFractionSetForPartialResumePosition() {
        let item = MediaItem(
            id: "1",
            title: "Movie",
            kind: .movie,
            runtime: 7200,
            resumePosition: 1800
        )
        XCTAssertEqual(item.resumeProgressFraction ?? 0, 0.25, accuracy: 0.0001)
    }

    func testResumeProgressFractionSetForPartialPercentageOnly() {
        let item = MediaItem(
            id: "1",
            title: "Episode",
            kind: .episode,
            runtime: 1800,
            playedPercentage: 0.5
        )
        XCTAssertEqual(item.resumeProgressFraction ?? 0, 0.5, accuracy: 0.0001)
    }

    func testResumeProgressFractionNilWhenResumePositionIsZero() {
        // Providers (e.g. Jellyfin PlaybackPositionTicks: 0, Plex viewOffset: 0)
        // report a non-nil but zero resume position for unwatched items — the hero
        // Play button must read "Play", not "Resume".
        let item = MediaItem(
            id: "1",
            title: "Movie",
            kind: .movie,
            runtime: 7200,
            resumePosition: 0
        )
        XCTAssertNil(item.resumeProgressFraction)
    }

    func testResumeProgressFractionNilWhenNotStarted() {
        let item = MediaItem(id: "1", title: "Movie", kind: .movie, runtime: 7200)
        XCTAssertNil(item.resumeProgressFraction)
    }

    /// The detail page's Play button reads this, which is why restarting a film
    /// already seen left that button showing nothing while the same title's card in
    /// a library row showed its progress correctly. Same gate, fourth place.
    func testResumeProgressFractionSurvivesTheWatchedMarkWhenThereIsAResumePoint() {
        let item = MediaItem(
            id: "1",
            title: "Movie",
            kind: .movie,
            runtime: 7200,
            resumePosition: 1800,
            isPlayed: true
        )
        XCTAssertEqual(item.resumeProgressFraction, 0.25)
    }

    func testResumeProgressFractionNilWhenWatchedWithNoResumePoint() {
        let item = MediaItem(
            id: "1",
            title: "Movie",
            kind: .movie,
            runtime: 7200,
            playedPercentage: 1,
            isPlayed: true
        )
        XCTAssertNil(item.resumeProgressFraction)
    }

    // MARK: Dolby format word

    func testDolbyFormatWordStripsBrand() {
        XCTAssertEqual(MediaBadge("Dolby Atmos", style: .dolby).dolbyFormatWord, "Atmos")
        XCTAssertEqual(MediaBadge("Dolby Vision", style: .dolby).dolbyFormatWord, "Vision")
        XCTAssertEqual(MediaBadge("Dolby Digital+", style: .dolby).dolbyFormatWord, "Digital+")
    }

    func testNonDolbyFormatWordIsFullLabel() {
        XCTAssertEqual(MediaBadge("4K", style: .spec).dolbyFormatWord, "4K")
    }

    func testRuntimeBadgeText() {        XCTAssertEqual((8880 as TimeInterval).runtimeBadgeText, "2h 28m")
        XCTAssertEqual((2820 as TimeInterval).runtimeBadgeText, "47m")
        XCTAssertEqual((3600 as TimeInterval).runtimeBadgeText, "1h")
        XCTAssertNil((0 as TimeInterval).runtimeBadgeText)
    }
}

/// A Continue Watching card was drawing its progress bar with no time beside it.
///
/// The bar needs only a *fraction*, which a provider can report directly; the label
/// needs a duration in seconds, and some titles arrive with the first and not the
/// second — a share file has no runtime until it has been played once, and a server
/// whose media was never probed reports none. The card then said a film was
/// part-watched without saying how much was left.
final class RecoveredRuntimeTests: XCTestCase {

    private func movie(
        runtime: TimeInterval? = nil,
        resume: TimeInterval? = nil,
        percentage: Double? = nil,
        versionDuration: TimeInterval? = nil
    ) -> MediaItem {
        var item = MediaItem(id: "m1", title: "West Side Story", kind: .movie)
        item.runtime = runtime
        item.resumePosition = resume
        item.playedPercentage = percentage
        if let versionDuration {
            item.versions = [MediaVersion(id: "v1", name: "File", duration: versionDuration)]
        }
        return item
    }

    /// The reported bug: a bar, and nothing beside it.
    func testAProgressBarWithoutARuntimeNowShowsATime() {
        let item = movie(resume: 3_600, percentage: 0.5)
        XCTAssertNotNil(item.resumeProgressFraction, "the bar was always drawn")
        XCTAssertNotNil(item.cardRuntimeText, "the time beside it was missing")
        XCTAssertTrue(item.cardRuntimeIsRemaining)
    }

    /// 3600s at the halfway mark is a two-hour film, so an hour is left.
    func testPositionOverFractionRecoversTheRuntime() {
        XCTAssertEqual(movie(resume: 3_600, percentage: 0.5).cardRuntimeText, 3_600.runtimeBadgeText)
    }

    /// The file's own duration is the true length and outranks the derivation.
    func testTheFilesDurationIsPreferredOverTheDerivation() {
        let item = movie(resume: 600, percentage: 0.5, versionDuration: 7_200)
        // 7200 × (1 − 0.5) = 3600 left, NOT the 600 the ratio would have implied.
        XCTAssertEqual(item.cardRuntimeText, 3_600.runtimeBadgeText)
    }

    /// A stated runtime always wins; none of this may perturb a normal item.
    func testAStatedRuntimeIsUnchanged() {
        let item = movie(runtime: 7_200, resume: 1_800, percentage: 0.25)
        XCTAssertEqual(item.cardRuntimeText, 5_400.runtimeBadgeText)
    }

    /// Dividing by a tiny fraction multiplies its rounding error into a wild
    /// duration. A confident "3h 40m left" that is invented is worse than a blank.
    func testAVanishinglySmallFractionIsNotExtrapolated() {
        XCTAssertNil(movie(resume: 60, percentage: 0.001).cardRuntimeText)
    }

    /// Nothing to work from stays blank rather than guessing.
    func testNoPositionMeansNoTime() {
        XCTAssertNil(movie(percentage: 0.4).cardRuntimeText)
        XCTAssertNil(movie().cardRuntimeText)
    }
}
