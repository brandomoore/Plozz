import XCTest
import CoreModels
@testable import ProviderJellyfin

final class JellyfinHybridProfileTests: XCTestCase {
    private func encoded(_ profile: JellyfinCapabilityProfile) throws -> [String: Any] {
        let data = try JSONEncoder().encode(profile)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func videoContainers(_ json: [String: Any]) throws -> [String] {
        let direct = try XCTUnwrap(json["DirectPlayProfiles"] as? [[String: Any]])
        return direct
            .filter { ($0["Type"] as? String) == "Video" }
            .compactMap { $0["Container"] as? String }
    }

    private let caps = MediaCapabilities(supportsHEVC: true, supportsAV1: true)

    // MARK: Off (default) — byte-for-byte today

    func testHybridOffDoesNotAdvertiseMatroska() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: false))
        let containers = try videoContainers(json)
        XCTAssertFalse(containers.contains { $0.contains("mkv") })
    }

    func testDefaultProfileUnchangedByFlagAddition() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let a = try encoder.encode(JellyfinCapabilityProfile.appleTV(capabilities: caps))
        let b = try encoder.encode(JellyfinCapabilityProfile.appleTV(capabilities: caps, hybridEngineEnabled: false))
        XCTAssertEqual(a, b)
    }

    // MARK: On — extra formats advertised

    func testHybridOnAdvertisesMatroska() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: true))
        let containers = try videoContainers(json)
        XCTAssertTrue(containers.contains { $0.contains("mkv") })
    }

    func testHybridOnAdvertisesTSFamilyContainers() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: true))
        let containers = try videoContainers(json)
        XCTAssertTrue(containers.contains { $0.contains("m2ts") })
        XCTAssertTrue(containers.contains { $0.contains("ts") })
    }

    func testHybridOnAddsDTSAndTrueHDToMP4Audio() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: true))
        let direct = try XCTUnwrap(json["DirectPlayProfiles"] as? [[String: Any]])
        let mp4 = try XCTUnwrap(direct.first { ($0["Type"] as? String) == "Video"
            && (($0["Container"] as? String)?.split(separator: ",").contains("mp4") == true) })
        let audio = try XCTUnwrap(mp4["AudioCodec"] as? String)
        XCTAssertTrue(audio.contains("dts"))
        XCTAssertTrue(audio.contains("truehd"))
    }

    func testHybridOffKeepsDTSGatedOnPassthrough() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: false))
        let direct = try XCTUnwrap(json["DirectPlayProfiles"] as? [[String: Any]])
        let mp4 = try XCTUnwrap(direct.first { ($0["Container"] as? String) == "mp4,m4v" })
        let audio = try XCTUnwrap(mp4["AudioCodec"] as? String)
        XCTAssertFalse(audio.contains("dts"))
        XCTAssertFalse(audio.contains("truehd"))
    }

    // MARK: Aether owns profile, interlace, and output-range decisions

    func testHybridOnAddsNoContainerScopedCodecRestriction() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: true))
        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])
        XCTAssertTrue(codecs.isEmpty)
    }

    func testHybridOnDropsInterlacedCodecRestriction() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: true))
        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])
        XCTAssertTrue(codecs.isEmpty)
    }

    func testHybridOnAdvertisesAV1Matroska() throws {
        let noAV1 = MediaCapabilities(supportsHEVC: true, supportsAV1: false)
        let json = try encoded(.appleTV(capabilities: noAV1, hybridEngineEnabled: true))

        let direct = try XCTUnwrap(json["DirectPlayProfiles"] as? [[String: Any]])
        let mkv = try XCTUnwrap(direct.first {
            ($0["Type"] as? String) == "Video" && (($0["Container"] as? String) ?? "").contains("mkv")
        })
        XCTAssertTrue(try XCTUnwrap(mkv["VideoCodec"] as? String).contains("av1"))
    }

    func testHybridOnAdvertisesDoViCapableMatroskaHEVC() throws {
        let doviCaps = MediaCapabilities(supportsHEVC: true, supportsDolbyVision: true)
        let json = try encoded(.appleTV(capabilities: doviCaps, hybridEngineEnabled: true))

        let direct = try XCTUnwrap(json["DirectPlayProfiles"] as? [[String: Any]])
        let mkv = try XCTUnwrap(direct.first {
            ($0["Type"] as? String) == "Video" && (($0["Container"] as? String) ?? "").contains("mkv")
        })
        XCTAssertTrue(try XCTUnwrap(mkv["VideoCodec"] as? String).contains("hevc"))

        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])
        XCTAssertTrue(codecs.isEmpty)
    }

    func testHybridOffHasNoContainerScopedCodecProfiles() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: false))
        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])
        XCTAssertFalse(codecs.contains { $0["Container"] != nil })
    }

    func testNativeGlobalHEVCDoViRangesDoNotRegress() throws {
        let json = try encoded(.appleTV(
            capabilities: MediaCapabilities(supportsHEVC: true, supportsDolbyVision: true),
            hybridEngineEnabled: false
        ))
        let codecs = try XCTUnwrap(json["CodecProfiles"] as? [[String: Any]])
        let globalHevc = try XCTUnwrap(codecs.first {
            ($0["Codec"] as? String) == "hevc" && $0["Container"] == nil
        })
        let conditions = try XCTUnwrap(globalHevc["Conditions"] as? [[String: Any]])
        let range = try XCTUnwrap(conditions.first { ($0["Property"] as? String) == "VideoRangeType" })
        let value = try XCTUnwrap(range["Value"] as? String)
        XCTAssertTrue(value.contains("DOVI"))
        XCTAssertTrue(value.contains("HDR10Plus"))
    }

    // MARK: Subtitle delivery — hybrid embeds image/styled subs (no burn-in transcode)

    private func subtitleMethods(_ json: [String: Any], format: String) throws -> [String] {
        let subs = try XCTUnwrap(json["SubtitleProfiles"] as? [[String: Any]])
        return subs
            .filter { ($0["Format"] as? String) == format }
            .compactMap { $0["Method"] as? String }
    }

    func testHybridOnEmbedsImageSubtitles() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: true))
        for format in ["pgssub", "dvdsub", "dvbsub", "xsub"] {
            XCTAssertEqual(try subtitleMethods(json, format: format), ["Embed"],
                           "\(format) must be Embed when the hybrid engine is wired in")
        }
    }

    func testHybridOnEmbedsStyledSubtitles() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: true))
        XCTAssertEqual(try subtitleMethods(json, format: "ass"), ["Embed"])
        XCTAssertEqual(try subtitleMethods(json, format: "ssa"), ["Embed"])
    }

    func testHybridOffBurnsInImageAndStyledSubtitles() throws {
        let json = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: false))
        for format in ["pgssub", "dvdsub", "dvbsub", "xsub", "ass", "ssa"] {
            XCTAssertEqual(try subtitleMethods(json, format: format), ["Encode"],
                           "\(format) must be Encode (burn-in) without the hybrid engine")
        }
    }

    func testHybridDoesNotChangeTextSubtitleDelivery() throws {
        let on = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: true))
        let off = try encoded(.appleTV(capabilities: caps, hybridEngineEnabled: false))
        for format in ["srt", "subrip"] {
            XCTAssertEqual(try subtitleMethods(on, format: format), ["External"])
            XCTAssertEqual(try subtitleMethods(off, format: format), ["External"])
        }
        XCTAssertEqual(try subtitleMethods(on, format: "vtt").sorted(), ["External", "Hls"])
    }
}
