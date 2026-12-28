#if os(iOS)
@testable import AppShelliOS
import AVFoundation
import CarPlay
import CoreModels
@testable import CoreUI
import FeatureLiveTVCore
import MediaPlayer
import UIKit
import XCTest

@MainActor
final class CarPlayLiveTVTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let enUS = Locale(identifier: "en_US_POSIX")

    private func makeChannel(
        name: String = "BBC One",
        category: String = "News",
        logoURL: URL? = URL(string: "https://example.com/logo.png")
    ) -> LiveTVPrototypeChannel {
        LiveTVPrototypeChannel(
            id: "ch-1",
            number: 101,
            name: name,
            category: category,
            symbol: "tv",
            accent: 0,
            source: .iptv,
            tagline: "",
            logoURL: logoURL
        )
    }

    private func makeProgram(
        id: String,
        title: String,
        subtitle: String = "",
        startOffset: TimeInterval,
        duration: TimeInterval,
        base: Date,
        artworkURL: URL? = nil,
        episode: String? = nil
    ) -> LiveTVPrototypeProgram {
        let start = base.addingTimeInterval(startOffset)
        return LiveTVPrototypeProgram(
            id: id,
            channelID: "ch-1",
            title: title,
            subtitle: subtitle,
            start: start,
            end: start.addingTimeInterval(duration),
            details: (artworkURL != nil || episode != nil)
                ? LiveTVProgramDetails(description: nil, episode: episode, categories: [], languages: [], rating: nil, artworkURL: artworkURL, endWasInferred: false)
                : nil
        )
    }

    func testRowPresentationShowsOnNowAndOnNextWithProgress() {
        let base = Date(timeIntervalSince1970: 1_700_000_000) // 22:13:20 UTC -> align to hour below
        let hour = Date(timeIntervalSince1970: floor(base.timeIntervalSince1970 / 3600) * 3600)
        let now = hour.addingTimeInterval(900) // +15m into 30m show
        let channel = makeChannel()
        let current = makeProgram(id: "p1", title: "Evening News", startOffset: 0, duration: 1800, base: hour)
        let next = makeProgram(id: "p2", title: "Weather Special", startOffset: 1800, duration: 1800, base: hour)

        let row = CarPlayLiveRowPresentation(
            channel: channel,
            current: current,
            next: next,
            now: now,
            locale: enUS,
            timeZone: utc,
            nowLabel: "Now",
            nextLabel: "Next"
        )

        XCTAssertEqual(row.text, "Now: Evening News")
        XCTAssertTrue(row.detailText?.hasPrefix("Next: Weather Special (") == true)
        XCTAssertTrue(row.detailText?.contains("Weather Special") == true)
        XCTAssertEqual(row.elapsed, 900, accuracy: 0.5)
        XCTAssertEqual(row.duration, 1800, accuracy: 0.5)
        XCTAssertEqual(row.progress, 0.5, accuracy: 0.01)
    }

    func testRowPresentationFallbacksWithoutNextOrCurrent() {
        let hour = Date(timeIntervalSince1970: 1_700_002_800)
        let now = hour.addingTimeInterval(600)
        let channel = makeChannel(name: "Sports HD", category: "Sports")
        let current = makeProgram(id: "p1", title: "Live Match", startOffset: 0, duration: 3600, base: hour)
        let next = makeProgram(id: "p2", title: "Post-Game Show", startOffset: 3600, duration: 1800, base: hour)

        let currentOnly = CarPlayLiveRowPresentation(
            channel: channel, current: current, next: nil, now: now,
            locale: enUS, timeZone: utc, nowLabel: "Now", nextLabel: "Next"
        )
        XCTAssertEqual(currentOnly.text, "Now: Live Match")
        XCTAssertTrue(currentOnly.detailText?.hasPrefix("Sports HD · ") == true)

        let nextOnly = CarPlayLiveRowPresentation(
            channel: channel, current: nil, next: next, now: now,
            locale: enUS, timeZone: utc, nowLabel: "Now", nextLabel: "Next"
        )
        XCTAssertEqual(nextOnly.text, "Sports HD")
        XCTAssertTrue(nextOnly.detailText?.contains("Post-Game Show") == true)
        XCTAssertEqual(nextOnly.duration, 0)

        let noGuide = CarPlayLiveRowPresentation(
            channel: channel, current: nil, next: nil, now: now,
            locale: enUS, timeZone: utc, nowLabel: "Now", nextLabel: "Next"
        )
        XCTAssertEqual(noGuide.text, "Sports HD")
        XCTAssertEqual(noGuide.detailText, "Sports")
        XCTAssertEqual(noGuide.progress, 0)
    }

    func testNowPlayingInfoPublishesProgramTimingAndPositionInsteadOfLiveOnly() {
        let hour = Date(timeIntervalSince1970: 1_700_002_800)
        let now = hour.addingTimeInterval(1200) // 20m into 60m show
        let channel = makeChannel(name: "BBC One")
        let program = makeProgram(
            id: "p1",
            title: "Planet Earth",
            subtitle: "Oceans",
            startOffset: 0,
            duration: 3600,
            base: hour
        )
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 36)).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
        }
        let artwork = CarPlayLiveArtwork.uncroppedArtwork(from: image)

        let playing = CarPlayLiveNowPlayingPresentation.info(
            channel: channel,
            program: program,
            now: now,
            behindLiveSeconds: 120,
            isPaused: false,
            artwork: artwork,
            locale: enUS,
            timeZone: utc
        )
        XCTAssertEqual(playing[MPMediaItemPropertyTitle] as? String, "Planet Earth")
        XCTAssertEqual(playing[MPMediaItemPropertyArtist] as? String, "BBC One")
        let album = playing[MPMediaItemPropertyAlbumTitle] as? String ?? ""
        XCTAssertTrue(album.hasPrefix("Oceans · "))
        XCTAssertTrue(album.contains("–"))
        XCTAssertEqual(playing[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, false)
        XCTAssertEqual(playing[MPMediaItemPropertyPlaybackDuration] as? Double ?? -1, 3600, accuracy: 0.5)
        XCTAssertEqual(playing[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1, 1080, accuracy: 0.5)
        XCTAssertEqual(playing[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.0)
        XCTAssertNotNil(playing[MPMediaItemPropertyArtwork])

        let paused = CarPlayLiveNowPlayingPresentation.info(
            channel: channel,
            program: program,
            now: now,
            behindLiveSeconds: 120,
            isPaused: true,
            artwork: nil,
            locale: enUS,
            timeZone: utc
        )
        XCTAssertEqual(paused[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0.0)
    }

    func testNowPlayingInfoFallsBackToLiveStreamWhenGuideMissing() {
        let channel = makeChannel(name: "Local TV", category: "Local")
        let info = CarPlayLiveNowPlayingPresentation.info(
            channel: channel,
            program: nil,
            now: Date(),
            behindLiveSeconds: 0,
            isPaused: false,
            artwork: nil,
            locale: enUS,
            timeZone: utc
        )
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Local TV")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Local")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertNil(info[MPMediaItemPropertyPlaybackDuration])
    }

    func testNowPlayingArtworkPrefersGuideImageThenFallsBackToLogo() async {
        let guideURL = URL(string: "https://example.com/guide.jpg")!
        let logoURL = URL(string: "https://example.com/logo.png")!
        let channel = makeChannel(logoURL: logoURL)
        let program = makeProgram(
            id: "p1", title: "Show", startOffset: 0, duration: 1800, base: Date(), artworkURL: guideURL
        )

        let guideImage = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }
        let logoImage = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { ctx in
            UIColor.systemRed.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let resolvedLogo = ChannelLogoResolvedArtwork(
            image: logoImage,
            plate: ChannelLogoUIKitLoader.defaultPlate(prefersLight: false),
            rendersInkLight: false,
            isTile: false,
            hasSourcePlate: false
        )

        var requestedGuide: [URL] = []
        var requestedLogo: [URL] = []
        let guideArtwork = await CarPlayLiveArtwork.loadNowPlayingArtwork(
            channel: channel,
            program: program,
            imageLoader: { url in
                requestedGuide.append(url)
                return guideImage
            },
            logoLoader: { url in
                requestedLogo.append(url)
                return resolvedLogo
            }
        )
        XCTAssertEqual(requestedGuide, [guideURL])
        XCTAssertTrue(requestedLogo.isEmpty, "Logo loader must not be called when guide image succeeds.")
        XCTAssertEqual(guideArtwork.bounds.size, CGSize(width: 160, height: 90))

        // When guide image fails, fall back to channel logo.
        requestedGuide = []
        requestedLogo = []
        let fallbackArtwork = await CarPlayLiveArtwork.loadNowPlayingArtwork(
            channel: channel,
            program: program,
            imageLoader: { url in
                requestedGuide.append(url)
                return nil
            },
            logoLoader: { url in
                requestedLogo.append(url)
                return resolvedLogo
            }
        )
        XCTAssertEqual(requestedGuide, [guideURL])
        XCTAssertEqual(requestedLogo, [logoURL])
        XCTAssertEqual(fallbackArtwork.bounds.size, CGSize(width: 600, height: 600))
    }

    func testCachedListLogoRendersNonEmptyFallbackBadge() {
        let channel = makeChannel(name: "ESPN", logoURL: nil)
        let image = CarPlayLiveArtwork.cachedListLogo(for: channel, size: CGSize(width: 44, height: 44), scale: 2)
        XCTAssertEqual(image.size, CGSize(width: 44, height: 44))
    }

    func testModelNextProgramFindsFollowingProgramAfterCurrentOrGap() throws {
        let hour = Date(timeIntervalSince1970: 1_700_002_800)
        let channel = makeChannel()
        let current = makeProgram(id: "p1", title: "Current", startOffset: 0, duration: 1800, base: hour)
        let next = makeProgram(id: "p2", title: "Next", startOffset: 1800, duration: 1800, base: hour)
        let later = makeProgram(id: "p3", title: "Later", startOffset: 3600, duration: 1800, base: hour)
        let model = LiveTVPrototypeModel(now: hour.addingTimeInterval(600), scenario: .noGuide, channels: [])
        try model.replaceCatalog(channels: [channel], programs: [later, next, current])

        XCTAssertEqual(model.currentProgram(for: "ch-1")?.id, "p1")
        XCTAssertEqual(model.nextProgram(for: "ch-1")?.id, "p2")

        model.synchronizeClock(to: hour.addingTimeInterval(-300))
        XCTAssertNil(model.currentProgram(for: "ch-1"))
        XCTAssertEqual(model.nextProgram(for: "ch-1")?.id, "p1")
    }

    func testBandwidthPolicyAdaptsToVideoSupportAndVehicleMotion() {
        // Non-video head units always prefer audio-only HLS.
        XCTAssertTrue(CarPlayLiveBandwidthPolicy.prefersAudioOnlyHLS(
            supportsVideoPlayback: false, isMotionRestricted: false, isExternalPlaybackActive: false
        ))
        XCTAssertTrue(CarPlayLiveBandwidthPolicy.prefersAudioOnlyHLS(
            supportsVideoPlayback: false, isMotionRestricted: true, isExternalPlaybackActive: false
        ))

        // Video-capable head units stay unrestricted while stationary (even before external playback flips true).
        XCTAssertFalse(CarPlayLiveBandwidthPolicy.prefersAudioOnlyHLS(
            supportsVideoPlayback: true, isMotionRestricted: false, isExternalPlaybackActive: false
        ))
        XCTAssertFalse(CarPlayLiveBandwidthPolicy.prefersAudioOnlyHLS(
            supportsVideoPlayback: true, isMotionRestricted: false, isExternalPlaybackActive: true
        ))

        // Once moving and video output drops, switch down to audio-only HLS.
        XCTAssertTrue(CarPlayLiveBandwidthPolicy.prefersAudioOnlyHLS(
            supportsVideoPlayback: true, isMotionRestricted: true, isExternalPlaybackActive: false
        ))
        // If external video playback is still active, keep video unrestricted.
        XCTAssertFalse(CarPlayLiveBandwidthPolicy.prefersAudioOnlyHLS(
            supportsVideoPlayback: true, isMotionRestricted: true, isExternalPlaybackActive: true
        ))
    }

    func testBandwidthPolicyAppliesAndClearsAVPlayerItemLimitsDynamically() {
        let item = AVPlayerItem(url: URL(string: "https://example.com/live/master.m3u8")!)
        XCTAssertEqual(item.preferredPeakBitRate, 0)
        XCTAssertEqual(item.preferredMaximumResolution, .zero)

        CarPlayLiveBandwidthPolicy.apply(to: item, prefersAudioOnly: true)
        XCTAssertEqual(item.preferredPeakBitRate, CarPlayLiveBandwidthPolicy.audioOnlyPeakBitRate)
        XCTAssertEqual(item.preferredMaximumResolution, CarPlayLiveBandwidthPolicy.audioOnlyMaximumResolution)

        CarPlayLiveBandwidthPolicy.apply(to: item, prefersAudioOnly: false)
        XCTAssertEqual(item.preferredPeakBitRate, 0)
        XCTAssertEqual(item.preferredMaximumResolution, .zero)
    }

    func testCategoriesIncludeFavoritesAllChannelsAndOrderedCategories() {
        let news = LiveTVPrototypeChannel(
            id: "c1", number: 1, name: "ABC", category: "News", symbol: "tv", accent: 0, source: .iptv, tagline: ""
        )
        let sport = LiveTVPrototypeChannel(
            id: "c2", number: 2, name: "ESPN", category: "Sports", symbol: "tv", accent: 1, source: .iptv, tagline: ""
        )
        let categories = CarPlayLiveCategory.build(
            from: [news, sport],
            favoriteIDs: ["c2"],
            orderedCategories: ["Sports", "News", "Empty"],
            favoritesTitle: "Favorites",
            allChannelsTitle: "All channels"
        )
        XCTAssertEqual(categories.map(\.title), ["Favorites", "All channels", "Sports", "News"])
        XCTAssertEqual(categories[0].channels.map(\.id), ["c2"])
        XCTAssertEqual(categories[1].channels.map(\.id), ["c1", "c2"])
        XCTAssertEqual(categories[2].channels.map(\.id), ["c2"])
        XCTAssertEqual(categories[3].channels.map(\.id), ["c1"])
    }
}
#endif
