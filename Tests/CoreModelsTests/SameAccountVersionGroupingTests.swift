import XCTest
@testable import CoreModels

/// Jellyfin can return each file as a separate item with one MediaSource, while Plex can group
/// those files under one item.
final class SameAccountVersionGroupingTests: XCTestCase {
    private let jellyAccount = "acct-jelly"
    private let plexAccount = "acct-plex"

    private func info(_ accountID: String) -> SourceServerInfo? {
        switch accountID {
        case jellyAccount: return SourceServerInfo(providerKind: .jellyfin, serverName: "Home Jellyfin")
        case plexAccount: return SourceServerInfo(providerKind: .plex, serverName: "Home Plex")
        default: return nil
        }
    }

    private func sameServerDuplicate(
        id: String,
        title: String = "Office Turbulence",
        year: Int = 2018,
        tmdb: String = "194",
        width: Int = 3840,
        height: Int = 2160,
        videoRange: String = "HDR10",
        sizeBytes: Int64? = nil
    ) -> MediaItem {
        MediaItem(
            id: id, title: title, kind: .movie, productionYear: year,
            providerIDs: ["Tmdb": tmdb],
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                video: .init(codec: "hevc", width: width, height: height,
                             videoRangeType: videoRange),
                audio: .init(codec: "eac3", channels: 6, channelLayout: "5.1")
            ),
            sourceAccountID: jellyAccount,
            versions: []
        )
    }

    // MARK: Merger — same-account duplicates

    func testTwoSameAccountSameTmdbItemsMergeIntoOneWithTwoSources() {
        let a = sameServerDuplicate(id: "jf-A")
        let b = sameServerDuplicate(id: "jf-B")
        let merged = MediaItemMerger.merge([a, b], serverInfo: info)
        XCTAssertEqual(merged.count, 1, "Same-account same-tmdb items must group")
        let result = merged[0]
        XCTAssertEqual(result.sources.count, 2, "Both backing items must be remembered as sources")
        XCTAssertEqual(Set(result.sources.map(\.accountID)), [jellyAccount])
        XCTAssertEqual(result.sources.map(\.itemID), ["jf-A", "jf-B"])
    }

    func testSameAccountMergeSynthesizesOneVersionPerBackingItem() {
        let a = sameServerDuplicate(id: "jf-A", videoRange: "HDR10")
        let b = sameServerDuplicate(id: "jf-B", videoRange: "DOVI")
        let merged = MediaItemMerger.merge([a, b], serverInfo: info)
        guard let primary = merged.first else { return XCTFail("Missing merged item") }

        XCTAssertEqual(primary.sources[0].versions.count, 1)
        XCTAssertEqual(primary.sources[1].versions.count, 1)
        XCTAssertEqual(primary.sources[0].versions[0].sourceItemID, "jf-A")
        XCTAssertEqual(primary.sources[0].versions[0].sourceAccountID, jellyAccount)
        XCTAssertEqual(primary.sources[1].versions[0].sourceItemID, "jf-B")
        XCTAssertEqual(primary.sources[1].versions[0].sourceAccountID, jellyAccount)

        XCTAssertEqual(primary.sources[0].versions[0].hdrLabel, "HDR10")
        XCTAssertEqual(primary.sources[1].versions[0].hdrLabel, "Dolby Vision")
    }

    func testTwoDifferentFilmsDoNotMergeEvenWhenOnSameAccount() {
        let dune = sameServerDuplicate(id: "jf-dune", title: "Dune", year: 2021, tmdb: "438631")
        let arrival = sameServerDuplicate(id: "jf-arrival", title: "Arrival", year: 2016, tmdb: "329865")
        let merged = MediaItemMerger.merge([dune, arrival], serverInfo: info)
        XCTAssertEqual(Set(merged.map(\.id)), ["jf-dune", "jf-arrival"])
        XCTAssertTrue(merged.allSatisfy { $0.sources.isEmpty },
                      "Items that don't share identity must not become each other's sources")
    }

    func testTwoSameTitleSameYearMoviesGroupViaTitleIdentityWhenNoIDs() {
        let a = MediaItem(id: "jf-A", title: "Some Indie Film", kind: .movie,
                          productionYear: 2018, sourceAccountID: jellyAccount)
        let b = MediaItem(id: "jf-B", title: "Some Indie Film", kind: .movie,
                          productionYear: 2018, sourceAccountID: jellyAccount)
        let merged = MediaItemMerger.merge([a, b], serverInfo: info)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].sources.map(\.itemID), ["jf-A", "jf-B"])
    }

    func testSeriesWithSameTitleYearDoNotMerge() {
        let a = MediaItem(id: "jf-S1", title: "House of Cards", kind: .series,
                          productionYear: 2013, sourceAccountID: jellyAccount)
        let b = MediaItem(id: "jf-S2", title: "House of Cards", kind: .series,
                          productionYear: 2013, sourceAccountID: jellyAccount)
        let merged = MediaItemMerger.merge([a, b], serverInfo: info)
        XCTAssertEqual(Set(merged.map(\.id)), ["jf-S1", "jf-S2"])
    }

    // MARK: MediaVersion.synthesized

    func testSynthesizedVersionCarriesBackingItemAndMediaFacts() {
        let item = sameServerDuplicate(id: "jf-A", width: 1920, height: 1080,
                                       videoRange: "SDR")
        let version = MediaVersion.synthesized(from: item)
        XCTAssertEqual(version.id, "synth:jf-A")
        XCTAssertEqual(version.sourceItemID, "jf-A")
        XCTAssertEqual(version.sourceAccountID, jellyAccount)
        XCTAssertEqual(version.resolutionLabel, "1080p")
        XCTAssertEqual(version.videoCodec, "hevc")
        XCTAssertEqual(version.audioCodec, "eac3")
        XCTAssertEqual(version.container, "mkv")
        XCTAssertFalse(version.isHDR)
    }

    func testSynthesizedVersionBadgesComeFromRealMetadataNotLossyFlattening() {
        let item = MediaItem(
            id: "jf-4K", title: "Fallout", kind: .movie, productionYear: 2024,
            providerIDs: ["Tmdb": "194"],
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                video: .init(codec: "hevc", width: 3840, height: 1600,
                             videoRange: "HDR", videoRangeType: "DOVIWithHDR10"),
                audio: .init(codec: "eac3", profile: "Dolby Atmos",
                             channels: 6, channelLayout: "5.1")
            ),
            sourceAccountID: jellyAccount,
            versions: []
        )
        let version = MediaVersion.synthesized(from: item)
        XCTAssertEqual(version.sourceMetadata, item.mediaInfo)
        XCTAssertTrue(version.isHDR)
        XCTAssertEqual(version.resolutionLabel, "4K")
        XCTAssertEqual(version.technicalBadges, item.mediaInfo?.technicalBadges)
        XCTAssertEqual(
            version.technicalBadges.map(\.label),
            ["4K", "Dolby Vision", "Dolby Digital+", "Dolby Atmos"]
        )
        XCTAssertEqual(version.technicalBadges[1].detail, "HDR10")
    }

    func testSynthesizedVersionPreservesHDR10PlusThatFlatteningWouldDrop() {
        let item = MediaItem(
            id: "jf-HDR10Plus", title: "Fallout", kind: .movie, productionYear: 2024,
            providerIDs: ["Tmdb": "194"],
            mediaInfo: MediaSourceMetadata(
                container: "mkv",
                video: .init(codec: "hevc", width: 3840, height: 2160,
                             videoRange: "HDR", videoRangeType: "HDR10Plus"),
                audio: .init(codec: "eac3", profile: "Dolby Atmos", channels: 6)
            ),
            sourceAccountID: jellyAccount,
            versions: []
        )
        let version = MediaVersion.synthesized(from: item)
        XCTAssertTrue(version.isHDR)
        XCTAssertEqual(version.hdrLabel, "HDR10+")
        XCTAssertTrue(version.technicalBadges.map(\.label).contains("HDR10+"))
    }

    func testSynthesized720pSDRVersionReadsAccurately() {
        let item = MediaItem(
            id: "jf-720", title: "Fallout", kind: .movie, productionYear: 2024,
            providerIDs: ["Tmdb": "194"],
            mediaInfo: MediaSourceMetadata(
                container: "mp4",
                video: .init(codec: "h264", width: 1280, height: 720,
                             videoRange: "SDR", videoRangeType: "SDR"),
                audio: .init(codec: "aac", channels: 2, channelLayout: "stereo")
            ),
            sourceAccountID: jellyAccount,
            versions: []
        )
        let version = MediaVersion.synthesized(from: item)
        XCTAssertFalse(version.isHDR)
        XCTAssertEqual(version.resolutionLabel, "720p")
        XCTAssertEqual(version.technicalBadges.map(\.label), ["720p", "SDR"])
    }

    func testHDRSiblingOutranksSDRSiblingInPickerOrder() {
        let sd = MediaVersion.synthesized(from: MediaItem(
            id: "jf-720", title: "Fallout", kind: .movie,
            providerIDs: ["Tmdb": "194"],
            mediaInfo: MediaSourceMetadata(
                video: .init(codec: "h264", width: 1280, height: 720,
                             videoRange: "SDR", videoRangeType: "SDR")),
            sourceAccountID: jellyAccount, versions: []))
        let uhd = MediaVersion.synthesized(from: MediaItem(
            id: "jf-4K", title: "Fallout", kind: .movie,
            providerIDs: ["Tmdb": "194"],
            mediaInfo: MediaSourceMetadata(
                video: .init(codec: "hevc", width: 3840, height: 2160,
                             videoRange: "HDR", videoRangeType: "HDR10Plus")),
            sourceAccountID: jellyAccount, versions: []))
        XCTAssertEqual([sd, uhd].sortedForPicker().map(\.sourceItemID), ["jf-4K", "jf-720"])
        XCTAssertEqual([uhd, sd].sortedForPicker().map(\.sourceItemID), ["jf-4K", "jf-720"])
    }

    func testResolverDiscoversSameAccountSiblingWhilstExcludingPrimaryItself() async {
        let primary = sameServerDuplicate(id: "jf-A")
        let sibling = sameServerDuplicate(id: "jf-B")
        let unrelated = MediaItem(id: "jf-other", title: "Other", kind: .movie,
                                  productionYear: 1999, providerIDs: ["Tmdb": "999"],
                                  sourceAccountID: jellyAccount)

        let sources = await CrossServerSourceResolver.resolve(
            primary: primary,
            otherAccountIDs: [jellyAccount],
            search: { _, _ in [primary, sibling, unrelated] },
            serverInfo: info
        )
        XCTAssertEqual(sources.count, 2, "Primary + sibling, unrelated excluded by identity")
        XCTAssertEqual(Set(sources.map(\.itemID)), ["jf-A", "jf-B"])
        XCTAssertEqual(Set(sources.map(\.accountID)), [jellyAccount])
    }

    // MARK: MediaItem.selectingSource — repoint to backing item

    func testSelectingSourceRepointsItemIDToBackingItem() {
        let primary = sameServerDuplicate(id: "jf-A")
        let siblingRef = MediaSourceRef(
            accountID: jellyAccount,
            itemID: "jf-B",
            providerKind: .jellyfin,
            versions: [MediaVersion.synthesized(from: sameServerDuplicate(id: "jf-B"))]
        )
        let retargeted = primary.selectingSource(siblingRef)
        XCTAssertEqual(retargeted.id, "jf-B")
        XCTAssertEqual(retargeted.sourceAccountID, jellyAccount)
        XCTAssertEqual(retargeted.selectedSourceAccountID, jellyAccount)
    }

    // MARK: Play routing — selecting a version picks the right backing item

    func testSelectingVersionRoutesPlaybackToItsBackingItemID() {
        let primary = sameServerDuplicate(id: "jf-720p", width: 1280, height: 720, videoRange: "SDR")
        let sibling = sameServerDuplicate(id: "jf-4K", width: 3840, height: 2160, videoRange: "HDR10")
        let merged = MediaItemMerger.merge([primary, sibling], serverInfo: info)
        guard let item = merged.first else { return XCTFail("Missing merged item") }
        let versions = item.sources.flatMap(\.versions).sortedForPicker()
        guard let fourKVersion = versions.first else { return XCTFail("Missing 4K version") }
        XCTAssertEqual(fourKVersion.sourceItemID, "jf-4K", "Sorted order must put 4K first")

        let retargeted = MediaItem.retargetedForPlayback(
            item: item, sources: item.sources,
            activeAccountID: jellyAccount,
            versionID: fourKVersion.id
        )
        XCTAssertEqual(retargeted.id, "jf-4K", "Play must repoint to the 4K backing item")
        XCTAssertNil(retargeted.selectedVersionID,
                     "Synthesized version ids must NOT leak as Jellyfin MediaSourceIds")
    }

    func testPlayRoutingFallsBackToBackingItemEvenIfSourcesListIsStale() {
        let primary = sameServerDuplicate(id: "jf-720p")
        let staleVersion = MediaVersion.synthesized(from:
            sameServerDuplicate(id: "jf-4K", width: 3840, height: 2160))
        let primaryRef = MediaSourceRef(accountID: jellyAccount, itemID: "jf-720p",
                                        providerKind: .jellyfin,
                                        versions: [MediaVersion.synthesized(from: primary), staleVersion])
        let retargeted = MediaItem.retargetedForPlayback(
            item: primary, sources: [primaryRef],
            activeAccountID: jellyAccount,
            versionID: staleVersion.id
        )
        XCTAssertEqual(retargeted.id, "jf-4K",
                       "Stale-sources race must NOT downgrade play to the primary item id")
        XCTAssertNil(retargeted.selectedVersionID)
    }

    func testPlayRoutingTracksFreshestSourcesAcrossAsyncDiscoveryExpansion() {
        let primary = sameServerDuplicate(id: "jf-720p", width: 1280, height: 720)
        let sibling = sameServerDuplicate(id: "jf-4K", width: 3840, height: 2160, videoRange: "HDR10")

        let preDiscoverySources = [MediaSourceRef(accountID: jellyAccount, itemID: "jf-720p",
                                                  providerKind: .jellyfin,
                                                  versions: [MediaVersion.synthesized(from: primary)])]
        let preResult = MediaItem.retargetedForPlayback(
            item: primary, sources: preDiscoverySources,
            activeAccountID: jellyAccount, versionID: nil
        )
        XCTAssertEqual(preResult.id, "jf-720p")

        let merged = MediaItemMerger.merge([primary, sibling], serverInfo: info)[0]
        let postVersions = merged.sources.flatMap(\.versions).sortedForPicker()
        let highlightedID = postVersions.first!.id // == synth:jf-4K
        let postResult = MediaItem.retargetedForPlayback(
            item: merged, sources: merged.sources,
            activeAccountID: jellyAccount, versionID: highlightedID
        )
        XCTAssertEqual(postResult.id, "jf-4K",
                       "After discovery, Play must follow the highlighted version's backing item")
    }

    // MARK: Stable picker ordering

    func testSortedForPickerOrdersByQualityRegardlessOfInsertionOrder() {
        let v4k = MediaVersion.synthesized(from: sameServerDuplicate(
            id: "jf-A", width: 3840, height: 2160, videoRange: "HDR10",
            sizeBytes: 60_000_000_000))
        let v1080 = MediaVersion.synthesized(from: sameServerDuplicate(
            id: "jf-B", width: 1920, height: 1080, videoRange: "SDR",
            sizeBytes: 8_000_000_000))

        let firstOpen = [v4k, v1080].sortedForPicker()
        let afterRefresh = [v1080, v4k].sortedForPicker()
        XCTAssertEqual(firstOpen.map(\.id), afterRefresh.map(\.id),
                       "Picker order must not depend on arrival/insertion order")
        XCTAssertEqual(firstOpen.map(\.sourceItemID), ["jf-A", "jf-B"],
                       "Higher qualityScore (4K HDR) must sort first")
    }

    func testSortedForPickerTiebreaksOnSizeThenStableID() {
        let a = MediaVersion(id: "jf-A", width: 1920, height: 1080,
                             sizeBytes: 10_000_000_000,
                             sourceItemID: "jf-A", sourceAccountID: jellyAccount)
        let b = MediaVersion(id: "jf-B", width: 1920, height: 1080,
                             sizeBytes: 20_000_000_000,
                             sourceItemID: "jf-B", sourceAccountID: jellyAccount)
        XCTAssertEqual([a, b].sortedForPicker().map(\.id), ["jf-B", "jf-A"],
                       "Larger file wins the size tiebreak")
        XCTAssertEqual([b, a].sortedForPicker().map(\.id), ["jf-B", "jf-A"])

        let c = MediaVersion(id: "jf-A", width: 1920, height: 1080,
                             sizeBytes: 10_000_000_000,
                             sourceItemID: "jf-A", sourceAccountID: jellyAccount)
        let d = MediaVersion(id: "jf-B", width: 1920, height: 1080,
                             sizeBytes: 10_000_000_000,
                             sourceItemID: "jf-B", sourceAccountID: jellyAccount)
        XCTAssertEqual([c, d].sortedForPicker().map(\.id), ["jf-A", "jf-B"])
        XCTAssertEqual([d, c].sortedForPicker().map(\.id), ["jf-A", "jf-B"])
    }
}
