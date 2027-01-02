import XCTest
@testable import CoreModels

final class ProfileSettingsTransferTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "ProfileSettingsTransferTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return d
    }

    func testCloudProfilePreferencesRoundTripAcrossDeviceFamiliesWithoutLeakingLocalChoices() throws {
        let viewer = "viewer"
        let source = makeDefaults()
        var style = SubtitleStyle.default
        style.textColor = .cyan
        SubtitleStyleStore(defaults: source, namespace: viewer).save(.init(base: style))
        SeriesTrackPreferenceStore(defaults: source, namespace: viewer).setAudioLanguage("fr", forKey: "series")
        VersionPreferenceStore(defaults: source, namespace: viewer).rememberVersion(
            .init(id: "episode-file", height: 1080, videoCodec: "hevc"), forTitle: "series"
        )
        MusicPlayerSettingsStore(defaults: source, namespace: viewer).saveShowTrackDetails(true)
        WatchlistBrowsePreferencesStore(namespace: viewer, defaults: source).save(.init(filter: .shows))
        UIDensitySettingsStore(defaults: source, namespace: viewer).save(.micro)
        let browse = LibraryBrowsePreferences(sort: .init(field: .releaseDate, direction: .descending))
        LibraryBrowsePreferencesStore(namespace: viewer, defaults: source).save(browse, at: "movies")
        func capture(_ defaults: UserDefaults, _ device: ClientDevice) -> [SyncRecordID: Data] {
            var records: [SyncRecordID: Data] = [:]
            ProfileSettingsTransfer.captureCloud(profileID: viewer, namespace: viewer, defaults: defaults,
                                                 device: device, fallback: [:], into: &records)
            return records
        }
        let original = capture(source, .appleTV)
        for device in [ClientDevice.iPhone, .iPad, .mac, .appleTV] {
            let peer = makeDefaults()
            let density = UIDensitySettingsStore(defaults: peer, namespace: viewer)
            density.save(.spacious)
            for (name, bytes) in original {
                let key = try XCTUnwrap(SyncRecordKey.parse(name))
                XCTAssertTrue(ProfileSettingsTransfer.applyCloud(key, value: bytes, namespace: viewer,
                                                                 defaults: peer, device: device))
            }
            XCTAssertEqual(SubtitleStyleStore(defaults: peer, namespace: viewer).load().base.textColor, .cyan)
            XCTAssertEqual(SeriesTrackPreferenceStore(defaults: peer, namespace: viewer).preference(forKey: "series")?.audioLanguage, "fr")
            XCTAssertEqual(VersionPreferenceStore(defaults: peer, namespace: viewer).preferredVersionDescriptor(forTitle: "series")?.height, 1080)
            XCTAssertTrue(MusicPlayerSettingsStore(defaults: peer, namespace: viewer).loadShowTrackDetails())
            XCTAssertEqual(WatchlistBrowsePreferencesStore(namespace: viewer, defaults: peer).load().filter, .shows)
            XCTAssertEqual(LibraryBrowsePreferencesStore(namespace: viewer, defaults: peer).preferences(at: "movies"), browse)
            XCTAssertEqual(density.load(), .spacious)
            XCTAssertTrue(ProfileSettingsTransfer.capture(namespace: nil, defaults: peer).isEmpty)
            XCTAssertEqual(capture(peer, device), original, "Receiving a preference must not manufacture a new edit")
        }
    }

    func testCloudNavigationAndWatchlistTitleFollowFamilyWhileOtherHomeRowsFollowProfile() throws {
        let phone = makeDefaults()
        let pad = makeDefaults()
        let peer = makeDefaults()
        func capture(_ source: UserDefaults, _ device: ClientDevice) -> [String: Data] {
            var result: [String: Data] = [:]
            ProfileSettingsTransfer.captureCloud(profileID: "viewer", namespace: nil, defaults: source,
                                                 device: device, fallback: [:], into: &result)
            return result
        }
        let layout = NavigationLibraryLayout(order: ["server:movies", NavigationLibraryLayout.homeKey],
                                             hiddenKeys: ["one", "two"], shownKeys: ["three", "four"])
        NavigationLibraryLayoutStore(defaults: phone).save(layout)
        var home = HomeLibraryVisibility.default
        home.setHomeRowName("Phone queue", for: .global(.watchlist))
        home.setHomeRowName("Next", for: .global(.upcoming))
        HomeLibraryVisibilityStore(defaults: phone).save(home)
        let padHome = HomeLibraryVisibilityStore(defaults: pad)
        var tablet = HomeLibraryVisibility.default
        tablet.setHomeRowName("Tablet queue", for: .global(.watchlist))
        padHome.save(tablet)
        let records = capture(phone, .iPhone)
        for (name, data) in records {
            let key = try XCTUnwrap(SyncRecordKey.parse(name))
            XCTAssertTrue(ProfileSettingsTransfer.applyCloud(key, value: data, namespace: nil, defaults: peer, device: .iPhone))
            XCTAssertEqual(ProfileSettingsTransfer.applyCloud(key, value: data, namespace: nil, defaults: pad, device: .iPad),
                           key.deviceFamily == nil)
        }
        XCTAssertEqual(NavigationLibraryLayoutStore(defaults: peer).load(), layout)
        XCTAssertEqual(HomeLibraryVisibilityStore(defaults: peer).load(), home)
        XCTAssertEqual(capture(peer, .iPhone), records)
        XCTAssertEqual(NavigationLibraryLayoutStore(defaults: pad).load(), .default)
        XCTAssertEqual(padHome.load().homeRowName(for: .global(.watchlist)), "Tablet queue")
        XCTAssertEqual(padHome.load().homeRowName(for: .global(.upcoming)), "Next")

        let shared = try XCTUnwrap(records.keys.compactMap(SyncRecordKey.parse).first { $0.deviceFamily == nil })
        XCTAssertTrue(ProfileSettingsTransfer.applyCloud(shared, value: nil, namespace: nil, defaults: peer, device: .iPhone))
        XCTAssertEqual(HomeLibraryVisibilityStore(defaults: peer).load().homeRowName(for: .global(.watchlist)), "Phone queue")
        XCTAssertNil(capture(peer, .iPhone)[shared.recordName])
        let title = try XCTUnwrap(records.keys.compactMap(SyncRecordKey.parse).first { $0.subkey == "watchlistName" })
        XCTAssertTrue(ProfileSettingsTransfer.applyCloud(title, value: nil, namespace: nil, defaults: peer, device: .iPhone))
        XCTAssertEqual(HomeLibraryVisibilityStore(defaults: peer).load(), .default)
        XCTAssertFalse(ProfileSettingsTransfer.applyCloud(title, value: nil, namespace: nil, defaults: pad, device: .iPad))
        XCTAssertEqual(padHome.load().homeRowName(for: .global(.watchlist)), "Tablet queue")
    }

    func testSeparatingWatchlistNameDoesNotRepublishUnchangedLegacyHome() throws {
        let defaults = makeDefaults()
        let store = HomeLibraryVisibilityStore(defaults: defaults)
        var home = HomeLibraryVisibility.default
        home.setHomeRowName("Saved", for: .global(.watchlist))
        store.save(home)
        let base = HomeLibraryVisibilityStore.storageKey
        let legacy = try XCTUnwrap(ProfileSettingsTransfer.capture(namespace: nil, defaults: defaults)[base])
        let name = SyncRecordKey(kind: .setting, id: "viewer", subkey: base).recordName
        func capture() -> Data? {
            var result: [String: Data] = [:]
            ProfileSettingsTransfer.captureCloud(profileID: "viewer", namespace: nil, defaults: defaults,
                device: .appleTV, fallback: [name: legacy], into: &result)
            return result[name]
        }
        XCTAssertEqual(capture(), legacy)
        home.setHomeRowName("Queue", for: .global(.watchlist))
        store.save(home)
        XCTAssertEqual(capture(), legacy)
        home.setHomeRowName("Soon", for: .global(.upcoming))
        store.save(home)
        XCTAssertNotEqual(try XCTUnwrap(capture()), legacy)
    }

    func testCaptureThenApplyRoundTripsAcrossStores() {
        let source = makeDefaults()
        source.set(Data([1, 2, 3]), forKey: "com.plozz.playbackSettings")
        source.set(true, forKey: "musicLyricsEnabled")
        source.set("sidebar", forKey: "navigationStyle")
        source.set(true, forKey: "preventsAccidentalExit")
        source.set(true, forKey: "detailZoomEnabled")

        let entries = ProfileSettingsTransfer.capture(namespace: nil, defaults: source)
        XCTAssertNotNil(entries["com.plozz.playbackSettings"])
        XCTAssertNotNil(entries["musicLyricsEnabled"])
        XCTAssertNil(entries["navigationStyle"], "One-time setup is not scoped to a device family")
        XCTAssertNil(entries["preventsAccidentalExit"], "tvOS-only settings must not be captured")
        XCTAssertNil(entries["detailZoomEnabled"], "Retired preferences must not be captured.")

        let target = makeDefaults()
        ProfileSettingsTransfer.apply(entries, namespace: nil, defaults: target)
        XCTAssertEqual(target.data(forKey: "com.plozz.playbackSettings"), Data([1, 2, 3]))
        XCTAssertEqual(target.bool(forKey: "musicLyricsEnabled"), true)
        XCTAssertNil(target.string(forKey: "navigationStyle"))
        XCTAssertNil(target.object(forKey: "preventsAccidentalExit"))
        XCTAssertNil(target.object(forKey: "detailZoomEnabled"))
    }

    func testNamespacedProfileKeysAreIsolated() {
        let source = makeDefaults()
        source.set(Data([9]), forKey: SettingsKey.scoped("com.plozz.appTheme", namespace: "kid"))

        let entries = ProfileSettingsTransfer.capture(namespace: "kid", defaults: source)
        XCTAssertEqual(entries["com.plozz.appTheme"], try? PropertyListSerialization.data(
            fromPropertyList: [Data([9])], format: .binary, options: 0
        ))

        let target = makeDefaults()
        ProfileSettingsTransfer.apply(entries, namespace: "kid", defaults: target)
        XCTAssertEqual(target.data(forKey: SettingsKey.scoped("com.plozz.appTheme", namespace: "kid")), Data([9]))
        XCTAssertNil(target.data(forKey: "com.plozz.appTheme"))
    }

    func testCircadianStaysLocalEvenWhenAnOlderDeviceSendsItsSettings() throws {
        let phone = makeDefaults()
        let tv = makeDefaults()
        let key = NightShiftSettingsStore.storageKey
        var phoneSettings = NightShiftSettings.default
        phoneSettings.isEnabled = true
        phoneSettings.scheduleMode = .manual
        phoneSettings.warmth = .onFire
        let legacyBlob = try PropertyListSerialization.data(
            fromPropertyList: [JSONEncoder().encode(phoneSettings)], format: .binary, options: 0
        )

        for namespace: String? in [nil, "viewer"] {
            NightShiftSettingsStore(defaults: phone, namespace: namespace).save(phoneSettings)
            XCTAssertNil(ProfileSettingsTransfer.capture(namespace: namespace, defaults: phone)[key])

            let receiver = NightShiftSettingsStore(defaults: tv, namespace: namespace)
            ProfileSettingsTransfer.apply([key: legacyBlob], namespace: namespace, defaults: tv)
            XCTAssertEqual(receiver.load(), .default, "Setup must not seed a new device from an older one")

            var tvSettings = NightShiftSettings.default
            tvSettings.dimness = .strong
            receiver.save(tvSettings)
            ProfileSettingsTransfer.applyOne(baseKey: key, blob: legacyBlob, namespace: namespace, defaults: tv)
            XCTAssertEqual(receiver.load(), tvSettings)
            ProfileSettingsTransfer.removeOne(baseKey: key, namespace: namespace, defaults: tv)
            XCTAssertEqual(receiver.load(), tvSettings)
        }
    }

    func testSnapshotSurvivesJSONRoundTrip() throws {
        let snap = ProfileSettingsSnapshot(profileID: "p1", entries: ["com.plozz.cardStyle": Data([7, 7])])
        let data = try JSONEncoder().encode(snap)
        XCTAssertEqual(try JSONDecoder().decode(ProfileSettingsSnapshot.self, from: data), snap)
    }

    func testCaptureIsByteStableAcrossJSONKeyOrder() {
        let orderA = Data(#"{"b":2,"a":1,"c":3}"#.utf8)
        let orderB = Data(#"{"c":3,"a":1,"b":2}"#.utf8)

        let dA = makeDefaults(); dA.set(orderA, forKey: "com.plozz.playbackSettings")
        let dB = makeDefaults(); dB.set(orderB, forKey: "com.plozz.playbackSettings")

        let capA = ProfileSettingsTransfer.capture(namespace: nil, defaults: dA)
        let capB = ProfileSettingsTransfer.capture(namespace: nil, defaults: dB)

        XCTAssertEqual(capA["com.plozz.playbackSettings"],
                       capB["com.plozz.playbackSettings"],
                       "capture must be byte-stable regardless of JSON key ordering")
    }

    func testCaptureIdempotentAndPreservesNonJSONData() {
        let d = makeDefaults()
        d.set(Data(#"{"z":1,"a":2}"#.utf8), forKey: "com.plozz.subtitleStyle")
        d.set(Data([0xFF, 0x00, 0x42]), forKey: "com.plozz.appTheme") // not JSON

        let first = ProfileSettingsTransfer.capture(namespace: nil, defaults: d)
        let second = ProfileSettingsTransfer.capture(namespace: nil, defaults: d)
        XCTAssertEqual(first, second, "capture must be deterministic for unchanged input")

        let target = makeDefaults()
        ProfileSettingsTransfer.apply(first, namespace: nil, defaults: target)
        XCTAssertEqual(target.data(forKey: "com.plozz.appTheme"), Data([0xFF, 0x00, 0x42]))
    }

    func testDictionaryPreferencesStayByteStableAcrossCaptureAndApply() throws {
        let source = makeDefaults()
        let receiver = makeDefaults()
        let key = "com.plozz.playback.preferredVersions"
        let entries = (0..<40).map { ("title-\($0)", "version-\($0)") }
        source.set(Dictionary(uniqueKeysWithValues: entries), forKey: key)
        let original = ProfileSettingsTransfer.capture(namespace: nil, defaults: source)
        for offset in 0..<20 {
            let reordered = Array(entries[offset...]) + Array(entries[..<offset])
            source.set(Dictionary(uniqueKeysWithValues: reordered), forKey: key)
            let captured = ProfileSettingsTransfer.capture(namespace: nil, defaults: source)
            XCTAssertEqual(captured, original)
            ProfileSettingsTransfer.apply(captured, namespace: nil, defaults: receiver)
            XCTAssertEqual(ProfileSettingsTransfer.capture(namespace: nil, defaults: receiver), original)
            XCTAssertEqual(receiver.dictionary(forKey: key) as? [String: String], Dictionary(uniqueKeysWithValues: entries))
        }
        source.set(["title": "changed-version"], forKey: key)
        XCTAssertNotEqual(ProfileSettingsTransfer.capture(namespace: nil, defaults: source), original)
    }

    func testHeroSetOrderIsCanonicalButSourceOrderStillMatters() throws {
        let defaults = makeDefaults()
        let key = "com.plozz.heroSettings"
        defaults.set(Data(#"{"randomLibraryKeys":["library-b","library-a"],"sources":["watchlist","continueWatching"]}"#.utf8), forKey: key)
        let first = ProfileSettingsTransfer.capture(namespace: nil, defaults: defaults)
        defaults.set(Data(#"{"randomLibraryKeys":["library-a","library-b"],"sources":["watchlist","continueWatching"]}"#.utf8), forKey: key)
        XCTAssertEqual(ProfileSettingsTransfer.capture(namespace: nil, defaults: defaults), first)
        let receiver = makeDefaults()
        ProfileSettingsTransfer.apply(first, namespace: nil, defaults: receiver)
        XCTAssertEqual(ProfileSettingsTransfer.capture(namespace: nil, defaults: receiver), first)
        defaults.set(Data(#"{"randomLibraryKeys":["library-a","library-b"],"sources":["continueWatching","watchlist"]}"#.utf8), forKey: key)
        XCTAssertNotEqual(ProfileSettingsTransfer.capture(namespace: nil, defaults: defaults), first)
    }

    func testNativeCollectionsRetainTypesOrderAndLegacyCompatibility() throws {
        let source = makeDefaults()
        let receiver = makeDefaults()
        let key = DetailPageSettingsStore.baseKey
        let values: [String: Any] = [
            "showsHeaderRatings": false, "maxHeaderRatings": 4,
            "ratingSourceOrder": ["tmdb", "imdb"],
            "futureField": [["z": "last", "a": "first"]],
            "opaque": Data([0xFF, 0x00, 0x42])
        ]
        let legacy = try PropertyListSerialization.data(fromPropertyList: [values], format: .binary, options: 0)
        ProfileSettingsTransfer.applyOne(baseKey: key, blob: legacy, namespace: "viewer", defaults: source)
        let captured = ProfileSettingsTransfer.capture(namespace: "viewer", defaults: source)
        let blob = try XCTUnwrap(captured[key])
        var format = PropertyListSerialization.PropertyListFormat.binary
        let decoded = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: blob, options: [], format: &format
        ) as? [Any])
        XCTAssertEqual(format, .xml)
        XCTAssertTrue(NSArray(array: decoded).isEqual(to: [values]), "Existing array-wrapper readers remain compatible")
        ProfileSettingsTransfer.applyOne(baseKey: key, blob: blob, namespace: "viewer", defaults: receiver)
        XCTAssertEqual(ProfileSettingsTransfer.capture(namespace: "viewer", defaults: receiver), captured)
        let actual = try XCTUnwrap(receiver.dictionary(forKey: SettingsKey.scoped(key, namespace: "viewer")))
        XCTAssertTrue(NSDictionary(dictionary: actual).isEqual(to: values))
        XCTAssertNil(receiver.object(forKey: key), "The default profile stays untouched")
        var reordered = values
        reordered["ratingSourceOrder"] = ["imdb", "tmdb"]
        source.set(reordered, forKey: SettingsKey.scoped(key, namespace: "viewer"))
        XCTAssertNotEqual(ProfileSettingsTransfer.capture(namespace: "viewer", defaults: source), captured)
    }

    func testNativeCollectionWithFractionalDateKeepsLosslessBinaryTransport() throws {
        let source = makeDefaults()
        let receiver = makeDefaults()
        let key = DetailPageSettingsStore.baseKey
        let value: [String: Any] = ["futureDate": Date(timeIntervalSinceReferenceDate: 123.456789)]
        source.set(value, forKey: key)
        let captured = ProfileSettingsTransfer.capture(namespace: nil, defaults: source)
        let blob = try XCTUnwrap(captured[key])
        var format = PropertyListSerialization.PropertyListFormat.xml
        _ = try PropertyListSerialization.propertyList(from: blob, options: [], format: &format)
        XCTAssertEqual(format, .binary)
        ProfileSettingsTransfer.apply(captured, namespace: nil, defaults: receiver)
        let actual = try XCTUnwrap(receiver.dictionary(forKey: key))
        XCTAssertTrue(NSDictionary(dictionary: actual).isEqual(to: value))
    }

    func testHeroCanonicalizationPreservesUnknownFieldsAndMalformedValues() throws {
        let key = "com.plozz.heroSettings"
        let defaults = makeDefaults()
        let raw = Data(#"{"randomLibraryKeys":["b","a"],"futureField":{"ordered":["z","a"]},"maxItems":7}"#.utf8)
        let legacy = try PropertyListSerialization.data(fromPropertyList: [raw], format: .binary, options: 0)
        ProfileSettingsTransfer.applyOne(baseKey: key, blob: legacy, namespace: nil, defaults: defaults)
        let applied = try XCTUnwrap(defaults.data(forKey: key))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: applied) as? [String: Any])
        XCTAssertEqual(object["randomLibraryKeys"] as? [String], ["a", "b"])
        XCTAssertEqual((object["futureField"] as? [String: Any])?["ordered"] as? [String], ["z", "a"])
        XCTAssertEqual(object["maxItems"] as? Int, 7)

        let malformed = Data(#"{"randomLibraryKeys":["b",4,"a"]}"#.utf8)
        let canonical = try XCTUnwrap(ProfileSettingsTransfer.canonicalize(malformed, baseKey: key) as? Data)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: canonical) as? NSDictionary,
            try JSONSerialization.jsonObject(with: malformed) as? NSDictionary
        )
    }
}
