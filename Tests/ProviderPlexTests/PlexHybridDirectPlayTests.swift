import XCTest
import CoreModels
@testable import ProviderPlex

final class PlexHybridDirectPlayTests: XCTestCase {

    private func makeClient(_ caps: MediaCapabilities, hybrid: Bool) -> PlexClient {
        PlexClient(
            baseURL: URL(string: "https://plex.host:32400")!,
            deviceProfile: PlexDeviceProfile(clientIdentifier: "dev1"),
            token: "TOKEN",
            http: StubHTTPClient(),
            capabilities: caps,
            hybridEngineEnabled: hybrid
        )
    }

    private func decodeMedia(_ json: String) throws -> (PlexMedia, PlexPart) {
        let wrapper = "{\"MediaContainer\":{\"Metadata\":[{\"ratingKey\":\"1\",\"Media\":[\(json)]}]}}"
        let response = try JSONDecoder().decode(PlexMediaContainerResponse.self, from: Data(wrapper.utf8))
        let media = try XCTUnwrap(response.MediaContainer.Metadata?.first?.Media?.first)
        let part = try XCTUnwrap(media.Part?.first)
        return (media, part)
    }

    private func canDirectPlay(_ json: String, caps: MediaCapabilities = .default, hybrid: Bool) throws -> Bool {
        let (media, part) = try decodeMedia(json)
        return makeClient(caps, hybrid: hybrid).canDirectPlay(media: media, part: part)
    }

    // MARK: Matroska container gated on the flag

    private let sdrMKV = """
    {"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"ac3",
     "Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
       {"id":10,"streamType":1,"index":0,"codec":"hevc"},
       {"id":11,"streamType":2,"index":1,"codec":"ac3"}
     ]}]}
    """

    func testMatroskaTranscodesWhenHybridOff() throws {
        let caps = MediaCapabilities(supportsHEVC: true)
        XCTAssertFalse(try canDirectPlay(sdrMKV, caps: caps, hybrid: false))
    }

    func testSDRMatroskaDirectPlaysWhenHybridOn() throws {
        let caps = MediaCapabilities(supportsHEVC: true)
        XCTAssertTrue(try canDirectPlay(sdrMKV, caps: caps, hybrid: true))
    }

    func testMPEGTSDirectPlaysWhenHybridOn() throws {
        let json = """
        {"id":1,"container":"mpegts","videoCodec":"h264","audioCodec":"ac3",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.ts","container":"mpegts","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"ac3"}
         ]}]}
        """
        XCTAssertFalse(try canDirectPlay(json, caps: .default, hybrid: false))
        XCTAssertTrue(try canDirectPlay(json, caps: .default, hybrid: true))
    }

    // MARK: DoVi-in-MKV is decoded on-device when the device supports Dolby Vision

    func testDolbyVisionMatroskaDirectPlaysWhenHybridOn() throws {
        let json = """
        {"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"ac3",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","DOVIPresent":true,"DOVIProfile":8},
           {"id":11,"streamType":2,"index":1,"codec":"ac3"}
         ]}]}
        """
        let caps = MediaCapabilities(supportsHEVC: true, supportsDolbyVision: true)
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: true),
                      "DoVi-in-MKV must direct-play on the on-device engine, not transcode")
    }

    func testDolbyVisionOutputConversionBelongsToAether() throws {
        let json = """
        {"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"ac3",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","DOVIPresent":true,"DOVIProfile":8},
           {"id":11,"streamType":2,"index":1,"codec":"ac3"}
         ]}]}
        """
        let caps = MediaCapabilities(supportsHEVC: true, supportsDolbyVision: false)
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: true))
    }

    func testHDR10MatroskaDirectPlaysOnHDRDisplayWithHybridOn() throws {
        let json = """
        {"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"dts",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","colorTrc":"smpte2084"},
           {"id":11,"streamType":2,"index":1,"codec":"dts"}
         ]}]}
        """
        let caps = MediaCapabilities(supportsHEVC: true, supportsHDR10: true)
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: true))
    }

    func testHDR10OutputConversionBelongsToAether() throws {
        let json = """
        {"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"dts",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","colorTrc":"smpte2084"},
           {"id":11,"streamType":2,"index":1,"codec":"dts"}
         ]}]}
        """
        let caps = MediaCapabilities(supportsHEVC: true, supportsHDR10: false, supportsHLG: false)
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: true))
    }

    func testHDR10PlusKeepsNativeOutputGateOnlyForNativeHosts() throws {
        for (container, hybrid) in [("mkv", true), ("mp4", false)] {
            let json = """
            {"id":1,"container":"\(container)","videoCodec":"hevc","audioCodec":"aac",
             "Part":[{"id":2,"key":"/library/parts/2/file.\(container)","container":"\(container)","Stream":[
               {"id":10,"streamType":1,"index":0,"codec":"hevc","colorTrc":"smpte2094-40"},
               {"id":11,"streamType":2,"index":1,"codec":"aac"}
             ]}]}
            """
            for hdr10 in [false, true] {
                let caps = MediaCapabilities(supportsHEVC: true, supportsHDR10: hdr10, supportsDolbyVision: false)
                XCTAssertEqual(try canDirectPlay(json, caps: caps, hybrid: hybrid), hybrid || hdr10)
            }
        }
    }

    // MARK: DTS / TrueHD audio in an Apple container gated on the flag

    private let dtsMP4 = """
    {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"dca",
     "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
       {"id":10,"streamType":1,"index":0,"codec":"h264"},
       {"id":11,"streamType":2,"index":1,"codec":"dca"}
     ]}]}
    """

    func testDTSTranscodesWhenHybridOffWithoutPassthrough() throws {
        XCTAssertFalse(try canDirectPlay(dtsMP4, caps: .default, hybrid: false))
    }

    func testDTSDirectPlaysWhenHybridOnWithoutPassthrough() throws {
        XCTAssertTrue(try canDirectPlay(dtsMP4, caps: .default, hybrid: true))
    }

    func testTrueHDDirectPlaysOnlyWhenHybridOn() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"truehd",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"truehd"}
         ]}]}
        """
        XCTAssertFalse(try canDirectPlay(json, caps: .default, hybrid: false))
        XCTAssertTrue(try canDirectPlay(json, caps: .default, hybrid: true))
    }

    func testInterlacedMp4DirectPlaysOnlyWhenHybridOn() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264","scanType":"interlaced"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        XCTAssertFalse(try canDirectPlay(json, caps: .default, hybrid: false))
        XCTAssertTrue(try canDirectPlay(json, caps: .default, hybrid: true))
    }

    // MARK: Non-regression — the common case is unaffected by the flag

    func testCommonH264AacMP4UnaffectedByFlag() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        XCTAssertTrue(try canDirectPlay(json, caps: .default, hybrid: false))
        XCTAssertTrue(try canDirectPlay(json, caps: .default, hybrid: true))
    }

    // MARK: FLAC audio — always decodable by AVFoundation

    func testFLACInMP4DirectPlaysNativelyWithoutHybrid() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"flac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"flac"}
         ]}]}
        """
        let caps = MediaCapabilities(supportsHEVC: true)
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: false),
                      "FLAC must direct-play natively (AVFoundation supports it since tvOS 11)")
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: true))
    }

    // MARK: Opus / Vorbis audio — hybrid decodable

    func testOpusInMKVDirectPlaysWhenHybridOn() throws {
        let json = """
        {"id":1,"container":"mkv","videoCodec":"hevc","audioCodec":"opus",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc"},
           {"id":11,"streamType":2,"index":1,"codec":"opus"}
         ]}]}
        """
        let caps = MediaCapabilities(supportsHEVC: true)
        XCTAssertFalse(try canDirectPlay(json, caps: caps, hybrid: false),
                       "Opus-in-MKV must not direct-play when hybrid is off (container blocked)")
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: true),
                      "Opus-in-MKV must direct-play on the hybrid engine")
    }

    func testOpusInAppleContainerDirectPlaysWhenHybridOn() throws {
        let json = """
        {"id":1,"container":"mp4","videoCodec":"h264","audioCodec":"opus",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mp4","container":"mp4","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"opus"}
         ]}]}
        """
        XCTAssertFalse(try canDirectPlay(json, caps: .default, hybrid: false),
                       "Opus-in-MP4 must not direct-play without hybrid (AVPlayer can't decode it)")
        XCTAssertTrue(try canDirectPlay(json, caps: .default, hybrid: true),
                      "Opus-in-MP4 must direct-play when hybrid is on (Plozzigen decodes it)")
    }

    func testVorbisInMKVDirectPlaysWhenHybridOn() throws {
        let json = """
        {"id":1,"container":"mkv","videoCodec":"h264","audioCodec":"vorbis",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mkv","container":"mkv","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"vorbis"}
         ]}]}
        """
        XCTAssertFalse(try canDirectPlay(json, caps: .default, hybrid: false))
        XCTAssertTrue(try canDirectPlay(json, caps: .default, hybrid: true))
    }

    // MARK: M2TS / TS transport-stream containers — hybrid only

    private let sdrM2TS = """
    {"id":1,"container":"m2ts","videoCodec":"h264","audioCodec":"ac3",
     "Part":[{"id":2,"key":"/library/parts/2/16000/file.m2ts","container":"m2ts","Stream":[
       {"id":10,"streamType":1,"index":0,"codec":"h264"},
       {"id":11,"streamType":2,"index":1,"codec":"ac3"}
     ]}]}
    """

    func testM2TSTranscodesWhenHybridOff() throws {
        XCTAssertFalse(try canDirectPlay(sdrM2TS, caps: .default, hybrid: false))
    }

    func testM2TSDirectPlaysWhenHybridOn() throws {
        XCTAssertTrue(try canDirectPlay(sdrM2TS, caps: .default, hybrid: true))
    }

    func testMTSDirectPlaysWhenHybridOn() throws {
        let json = """
        {"id":1,"container":"mts","videoCodec":"h264","audioCodec":"aac",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.mts","container":"mts","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"h264"},
           {"id":11,"streamType":2,"index":1,"codec":"aac"}
         ]}]}
        """
        XCTAssertFalse(try canDirectPlay(json, caps: .default, hybrid: false))
        XCTAssertTrue(try canDirectPlay(json, caps: .default, hybrid: true))
    }

    func testHEVCM2TSWithHDR10DirectPlaysOnHDRDisplayWithHybridOn() throws {
        let json = """
        {"id":1,"container":"m2ts","videoCodec":"hevc","audioCodec":"eac3",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.m2ts","container":"m2ts","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","colorTrc":"smpte2084"},
           {"id":11,"streamType":2,"index":1,"codec":"eac3"}
         ]}]}
        """
        let caps = MediaCapabilities(supportsHEVC: true, supportsHDR10: true)
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: true))
    }

    func testHEVCM2TSWithHDR10LeavesSDRConversionToAether() throws {
        let json = """
        {"id":1,"container":"m2ts","videoCodec":"hevc","audioCodec":"eac3",
         "Part":[{"id":2,"key":"/library/parts/2/16000/file.m2ts","container":"m2ts","Stream":[
           {"id":10,"streamType":1,"index":0,"codec":"hevc","colorTrc":"smpte2084"},
           {"id":11,"streamType":2,"index":1,"codec":"eac3"}
         ]}]}
        """
        let caps = MediaCapabilities(supportsHEVC: true, supportsHDR10: false, supportsHLG: false)
        XCTAssertTrue(try canDirectPlay(json, caps: caps, hybrid: true))
        XCTAssertFalse(try canDirectPlay(json, caps: caps, hybrid: false))
    }
}
