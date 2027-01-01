import CoreModels
import Foundation
import XCTest
@testable import ProviderIPTV

/// Xtream panels report each series episode's probed streams in `get_series_info` (`info.video`,
/// `info.audio`, `info.bitrate`). The fixtures are trimmed copies of real panel answers.
final class IPTVStreamFactsTests: XCTestCase {
    private static func object(_ json: String) throws -> IPTVObject {
        try JSONDecoder().decode(IPTVObject.self, from: Data(json.utf8))
    }

    private static let series = IPTVRecord(
        item: MediaItem(id: "series:26804", title: "Before", kind: .series, libraryID: "series"), streamID: "26804"
    )

    private static func episode(_ info: String) throws -> MediaItem {
        let season = IPTVMapping.season(series, number: 1)
        let entry = try object(#"{"id":"1142436","episode_num":1,"title":"The Imposter","container_extension":"mkv","info":"# + info + "}")
        return try IPTVMapping.episode(entry, series: series, season: season).item
    }

    /// A 4K HDR10 episode: HEVC Main 10 at 3840×1920 (2:1 frame), PQ transfer, E-AC-3 5.1.
    private static let ultraHD = #"""
    {"duration_secs":2154,"bitrate":25009,
     "video":{"codec_name":"hevc","profile":"2","codec_tag_string":"[0][0][0][0]","width":3840,"height":1920,
              "pix_fmt":"yuv420p10le","color_transfer":"smpte2084","field_order":"progressive",
              "avg_frame_rate":"24000/1001","r_frame_rate":"24000/1001"},
     "audio":{"codec_name":"eac3","profile":"1","channels":6,"channel_layout":"5.1(side)","sample_rate":"48000",
              "bit_rate":"256000","tags":{"language":"eng"}}}
    """#

    func testEpisodeKeepsThePanelsStreamFacts() throws {
        let item = try Self.episode(Self.ultraHD)
        let facts = try XCTUnwrap(item.mediaInfo)
        XCTAssertEqual(facts.container, "mkv")
        XCTAssertEqual(facts.video?.codec, "hevc")
        XCTAssertNil(facts.video?.codecTag, "Matroska's empty tag is not a FourCC.")
        XCTAssertEqual(facts.video?.profile, "Main 10")
        XCTAssertEqual(facts.video?.width, 3840)
        XCTAssertEqual(facts.video?.height, 1920)
        XCTAssertEqual(facts.video?.bitDepth, 10)
        XCTAssertEqual(facts.video?.isInterlaced, false)
        XCTAssertEqual(facts.video?.colorTransfer, "smpte2084")
        XCTAssertEqual(facts.video?.bitrate, 25_009_000, "The file's total stands in for the missing per-stream rate.")
        XCTAssertEqual(try XCTUnwrap(facts.video?.frameRate), 23.976, accuracy: 0.001)
        XCTAssertEqual(facts.audio?.codec, "eac3")
        XCTAssertNil(facts.audio?.profile, "A numeric ffprobe profile id is dropped.")
        XCTAssertEqual(facts.audio?.channels, 6)
        XCTAssertEqual(facts.audio?.sampleRate, 48_000)
        XCTAssertEqual(facts.audio?.bitrate, 256_000)
        XCTAssertEqual(facts.audio?.language, "eng")
        XCTAssertEqual(item.runtime, 2154)
        XCTAssertEqual(item.technicalBadges.map(\.accessibilityText), ["4K", "HDR10", "Dolby Digital+ 5.1"])
    }

    func testImpossibleBitrateIsDroppedInsteadOfOverflowing() throws {
        XCTAssertNil(try Self.episode(#"{"bitrate":"9223372036854775807"}"#).mediaInfo?.bitrate)
    }

    func testStandardDynamicRangeEpisodeReadsItsRealResolution() throws {
        let item = try Self.episode(#"""
        {"bitrate":2198,
         "video":{"codec_name":"h264","profile":"100","width":1280,"height":720,"pix_fmt":"yuv420p",
                  "bits_per_raw_sample":"8","color_transfer":"bt709","avg_frame_rate":"25/1"},
         "audio":{"codec_name":"aac","profile":"1","channels":2,"channel_layout":"stereo"}}
        """#)
        XCTAssertEqual(item.mediaInfo?.video?.profile, "High")
        XCTAssertEqual(item.mediaInfo?.video?.bitDepth, 8)
        XCTAssertEqual(item.mediaInfo?.video?.frameRate, 25)
        XCTAssertEqual(item.technicalBadges.map(\.label), ["720p", "SDR"], "Stereo is not a highlight.")
    }

    func testDolbyVisionConfigurationRecordIsKept() throws {
        let item = try Self.episode(#"""
        {"video":{"codec_name":"hevc","width":3840,"height":2160,"pix_fmt":"yuv420p10le","color_transfer":"smpte2084",
                  "side_data_list":[{"side_data_type":"DOVI configuration record","dv_profile":8,
                                     "dv_bl_signal_compatibility_id":1}]},
         "audio":null}
        """#)
        XCTAssertEqual(item.mediaInfo?.video?.dolbyVisionProfile, 8)
        XCTAssertEqual(item.mediaInfo?.video?.videoRangeType, "DOVIWithHDR10")
        XCTAssertNil(item.mediaInfo?.audio)
        XCTAssertEqual(item.technicalBadges.map(\.accessibilityText), ["4K", "Dolby Vision HDR10"])
    }

    /// Dolby Vision profile 5 has no HDR10 base layer, so the panel reports no transfer at all (a real 4K-A+ episode).
    /// Matroska keeps each stream's rate only in its `BPS` statistics tag.
    func testDolbyVisionProfileFiveAndMatroskaStatisticsTags() throws {
        let item = try Self.episode(#"""
        {"bitrate":28402,
         "video":{"codec_name":"hevc","profile":"Main 10","width":3840,"height":1746,"pix_fmt":"yuv420p10le",
                  "tags":{"language":"eng","BPS":"24541954","DURATION":"00:59:52.422166666"},
                  "side_data_list":[{"side_data_type":"DOVI configuration record","dv_version_major":1,"dv_profile":5,
                                     "dv_level":6,"rpu_present_flag":1,"el_present_flag":0,"bl_present_flag":1,
                                     "dv_bl_signal_compatibility_id":0}]},
         "audio":{"codec_name":"ac3","channels":6,"channel_layout":"5.1(side)","sample_rate":"48000",
                  "tags":{"language":"eng","BPS":"640000"}}}
        """#)
        let facts = try XCTUnwrap(item.mediaInfo)
        XCTAssertEqual(facts.video?.dolbyVisionProfile, 5)
        XCTAssertEqual(facts.video?.videoRangeType, "DOVI")
        XCTAssertNil(facts.video?.colorTransfer)
        XCTAssertEqual(facts.video?.profile, "Main 10", "A named profile is kept as written.")
        XCTAssertEqual(facts.video?.bitrate, 24_541_954, "The stream's own rate wins over the file's total.")
        XCTAssertEqual(facts.bitrate, 28_402_000)
        XCTAssertEqual(facts.audio?.bitrate, 640_000)
        XCTAssertEqual(item.technicalBadges.map(\.label).first, "4K", "A 3840-wide scope frame is still 4K.")
        XCTAssertTrue(item.technicalBadges.map(\.accessibilityText).contains { $0.hasPrefix("Dolby Vision") })
    }

    func testMovieWithOnlyAFileBitrateKeepsItWithoutInventingStreams() throws {
        let movie = IPTVRecord(
            item: MediaItem(id: "movie:1", title: "Movie", kind: .movie, libraryID: "movies"),
            streamID: "1", container: "mkv"
        )
        let enriched = IPTVMapping.enrich(movie, with: try Self.object(
            #"{"plot":"Plot","bitrate":9150,"duration_secs":6000,"video":null,"audio":null}"#
        ))
        let facts = try XCTUnwrap(enriched.item.mediaInfo)
        XCTAssertEqual(facts.bitrate, 9_150_000)
        XCTAssertEqual(facts.container, "mkv")
        XCTAssertNil(facts.video, "A bare bitrate says nothing about the picture; nothing is invented.")
        XCTAssertNil(facts.audio)
        XCTAssertTrue(enriched.item.technicalBadges.isEmpty, "No resolution, range or audio badge from a bitrate.")
        let version = MediaVersion.synthesized(from: enriched.item)
        XCTAssertEqual(version.bitrate, 9_150_000, "The version row can still show the file's bitrate.")
        XCTAssertNil(version.resolutionLabel)
        XCTAssertEqual(enriched.item.runtime, 6000)
    }

    func testPanelWithoutAnyFactsStoresNone() throws {
        let movie = IPTVRecord(
            item: MediaItem(id: "movie:1", title: "Movie", kind: .movie, libraryID: "movies"),
            streamID: "1", container: "mkv"
        )
        let enriched = IPTVMapping.enrich(movie, with: try Self.object(
            #"{"plot":"Plot","bitrate":"0","video":[],"audio":[]}"#
        ))
        XCTAssertNil(enriched.item.mediaInfo)
    }

    func testSeriesInfoNeverCarriesFileFacts() throws {
        let enriched = IPTVMapping.enrich(Self.series, with: try Self.object(
            #"{"plot":"Plot","video":{"codec_name":"hevc","width":3840,"height":2160}}"#
        ))
        XCTAssertNil(enriched.item.mediaInfo)
    }

    // MARK: - The name's 4K claim

    private static func listed(_ name: String, container: String = "mkv", library: String = "movies") throws -> IPTVRecord {
        let value: IPTVObject = [
            library == "series" ? "series_id" : "stream_id": .text("26804"),
            "name": .text(name), "container_extension": .text(container),
        ]
        return try IPTVMapping.listEntry(value, library: library)
    }

    /// Panels give movies no stream facts. A 4K code in the name was right for every sampled title that carried one,
    /// so it becomes the movie's resolution badge; every other name claims nothing (720p and 1080p look alike).
    func testFourKInTheNameIsTheMoviesResolutionUntilRealFactsArrive() throws {
        let claimed = try Self.listed("4K-A+ - Before (2024) (US)")
        XCTAssertEqual(claimed.item.mediaInfo?.declaredResolution, "4K")
        XCTAssertNil(claimed.item.mediaInfo?.video, "The claim is not a stream.")
        XCTAssertEqual(claimed.item.technicalBadges.map(\.label), ["4K"])
        XCTAssertEqual(try Self.listed("UHD-EN - Dune (2021)").item.mediaInfo?.declaredResolution, "4K")

        for plain in ["A+ - Before (2024) (US)", "EN-HDR - Film (2020)", "Before (2024)"] {
            let item = try Self.listed(plain).item
            XCTAssertNil(item.mediaInfo, plain)
            XCTAssertTrue(item.technicalBadges.isEmpty, "\(plain) claims neither 720p nor 1080p")
        }

        let detailed = IPTVMapping.enrich(claimed, with: try Self.object(#"{"bitrate":20344,"video":null}"#))
        XCTAssertEqual(detailed.item.mediaInfo?.declaredResolution, "4K", "A bitrate-only answer keeps the claim.")
        XCTAssertEqual(detailed.item.mediaInfo?.bitrate, 20_344_000)

        let probed = IPTVMapping.enrich(claimed, with: try Self.object(
            #"{"video":{"codec_name":"h264","width":1920,"height":1080}}"#
        ))
        XCTAssertNil(probed.item.mediaInfo?.declaredResolution, "Real dimensions replace the claim.")
        XCTAssertEqual(probed.item.technicalBadges.first?.label, "1080p")
    }

    func testEpisodeTakesTheSeriesClaimOnlyWithoutItsOwnVideo() throws {
        let series = try Self.listed("4K-NF - Before (2024)", container: "", library: "series")
        XCTAssertEqual(series.item.mediaInfo?.declaredResolution, "4K")
        XCTAssertTrue(series.item.technicalBadges.isEmpty, "A series has no single file to badge.")
        let season = IPTVMapping.season(series, number: 1)
        func episode(_ info: String) throws -> MediaItem {
            let entry = try Self.object(
                #"{"id":"1142436","episode_num":1,"title":"Pilot","container_extension":"mkv","info":"# + info + "}"
            )
            return try IPTVMapping.episode(entry, series: series, season: season).item
        }
        XCTAssertEqual(try episode(#"{"audio":{"codec_name":"aac","channels":2}}"#).technicalBadges.first?.label, "4K")
        XCTAssertEqual(try episode("{}").technicalBadges.map(\.label), ["4K"])
        let real = try episode(#"{"video":{"codec_name":"h264","width":1920,"height":1080}}"#)
        XCTAssertEqual(real.technicalBadges.first?.label, "1080p", "The panel's own facts beat the name.")
        XCTAssertNil(real.mediaInfo?.declaredResolution)
    }

    /// Some panels report a file's embedded cover picture as the video stream.
    func testEmbeddedCoverPictureIsNotTheVideo() throws {
        for picture in [
            #"{"codec_name":"png","width":5759,"height":3239}"#,
            #"{"codec_name":"mjpeg","width":3840,"height":2160}"#,
            #"{"codec_name":"h264","width":3840,"height":2160,"disposition":{"attached_pic":1}}"#,
        ] {
            let item = try Self.episode(#"{"bitrate":4285,"video":"# + picture + #","audio":{"codec_name":"aac","channels":2}}"#)
            XCTAssertNil(item.mediaInfo?.video, picture)
            XCTAssertEqual(item.mediaInfo?.audio?.codec, "aac")
            XCTAssertFalse(item.technicalBadges.contains { $0.label == "4K" }, picture)
        }
        XCTAssertNil(try Self.episode(#"{"video":{"codec_name":"png","width":1000,"height":1500}}"#).mediaInfo)
    }

    // MARK: - Low-grade copies

    func testLowGradeCopiesAreSDAviFilesAndCamcorderRecordings() throws {
        func value(_ name: String, _ container: String? = "mkv") -> IPTVObject {
            var value: IPTVObject = ["stream_id": .text("1"), "name": .text(name)]
            if let container { value["container_extension"] = .text(container) }
            return value
        }
        XCTAssertTrue(IPTVMapping.isLowGradeCopy(value("FR - Le Film (1999)", "avi")))
        XCTAssertTrue(IPTVMapping.isLowGradeCopy(value("FR - Le Film (1999)", "AVI")))
        XCTAssertTrue(IPTVMapping.isLowGradeCopy(value("EN-CAM - Superman  (2025)")))
        XCTAssertTrue(IPTVMapping.isLowGradeCopy(value("IN-CAM - Eetha (2026)", nil)), "A series has no container.")
        XCTAssertFalse(IPTVMapping.isLowGradeCopy(value("EN - Superman  (2025)")))
        XCTAssertFalse(IPTVMapping.isLowGradeCopy(value("EN - Camera Buff (1979)")), "CAM only as a code.")
        XCTAssertFalse(IPTVMapping.isLowGradeCopy(value("4K-EN - Dune (2021)", "mp4")))
    }

    func testOnlyLowGradeCopiesWithAnotherCopyAreSuperseded() throws {
        func record(_ id: String, tmdb: String?) -> IPTVRecord {
            var item = MediaItem(id: id, title: id, kind: .movie, libraryID: "movies")
            item.providerIDs["tmdb"] = tmdb
            return IPTVRecord(item: item)
        }
        var copies = IPTVCopySupersession()
        copies.add(record("movie:avi-dup", tmdb: "7"), isLowGrade: true)
        copies.add(record("movie:cam-dup", tmdb: "7"), isLowGrade: true)
        copies.add(record("movie:only-avi", tmdb: "8"), isLowGrade: true)
        copies.add(record("movie:avi-no-id", tmdb: nil), isLowGrade: true)
        copies.add(record("movie:mkv", tmdb: "7"), isLowGrade: false)
        copies.add(record("movie:cam-late", tmdb: "9"), isLowGrade: true)
        copies.add(record("movie:mkv-9", tmdb: "9"), isLowGrade: false)
        XCTAssertEqual(Set(copies.superseded()), ["movie:avi-dup", "movie:cam-dup", "movie:cam-late"])
        var none = IPTVCopySupersession()
        none.add(record("movie:only-avi", tmdb: "8"), isLowGrade: true)
        XCTAssertEqual(none.superseded(), [], "A title's only copy is kept, whatever its grade.")
    }

    /// Most episodes tag their audio's language, as `language` or `LANGUAGE`; `und` says nothing.
    func testEpisodeAudioLanguageIsKept() throws {
        let tagged = try Self.episode(#"{"audio":{"codec_name":"aac","channels":2,"tags":{"LANGUAGE":"TUR","title":"Türkçe"}}}"#)
        XCTAssertEqual(tagged.mediaInfo?.audio?.language, "tur")
        XCTAssertEqual(tagged.mediaInfo?.audioLanguages, ["tur"])
        let lower = try Self.episode(#"{"audio":{"codec_name":"eac3","channels":6,"tags":{"language":"eng"}}}"#)
        XCTAssertEqual(lower.mediaInfo?.audioLanguages, ["eng"])
        let undetermined = try Self.episode(#"{"audio":{"codec_name":"aac","channels":2,"tags":{"language":"und"}}}"#)
        XCTAssertNil(undetermined.mediaInfo?.audio?.language)
        XCTAssertNil(undetermined.mediaInfo?.audioLanguages)
    }
}
