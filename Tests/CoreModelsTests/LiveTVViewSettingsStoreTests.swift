import XCTest
@testable import CoreModels

final class LiveTVViewSettingsStoreTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "LiveTVViewSettingsStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testMissingValuesLoadDocumentedDefaults() {
        let settings = LiveTVViewSettingsStore(defaults: makeDefaults()).load()

        XCTAssertFalse(settings.sortByName)
        XCTAssertTrue(settings.autoPreview)
        XCTAssertFalse(settings.hasChosenAutoPreview)
        XCTAssertFalse(settings.allowsAutomaticPreview)
        XCTAssertFalse(settings.keepWatchingWhileBrowsing)
        XCTAssertFalse(settings.wifiOnly)
        XCTAssertTrue(settings.showsRecentChannels)
        XCTAssertTrue(settings.startsWithCategories)
        XCTAssertEqual(settings.guideUpdateInterval, .twelveHours)
        XCTAssertEqual(settings.channelFilterStyle, .favouriteFilters, "Smart Guides are the default")
        XCTAssertEqual(settings.guideDensity, .dense, "Dense is the default: a short slot's title takes a second line")
        XCTAssertEqual(settings.guideDisplay, .guide, "The guide is the default; the channel list is chosen or used when there's no guide")
        XCTAssertEqual(settings.guideWallpaper, .rotate, "A new wallpaper each time the guide opens is the default")
        XCTAssertTrue(settings.deduplicateChannels, "Channel deduplication is ON by default")
        XCTAssertEqual(settings.providerPriority, [])
    }

    func testDeduplicateChannelsPersistsForEachProfileAndIgnoresMalformedValues() {
        let defaults = makeDefaults()
        let storeA = LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a")
        let storeB = LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-b")
        XCTAssertTrue(storeA.load().deduplicateChannels)
        XCTAssertTrue(storeB.load().deduplicateChannels)

        var settings = storeA.load()
        settings.deduplicateChannels = false
        settings.providerPriority = ["westtv", " ", "northtv", "westtv"]
        storeA.save(settings)

        let reloadedA = LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load()
        XCTAssertFalse(reloadedA.deduplicateChannels)
        XCTAssertEqual(reloadedA.providerPriority, ["westtv", "northtv"])
        XCTAssertTrue(storeB.load().deduplicateChannels)
        XCTAssertEqual(storeB.load().providerPriority, [])

        defaults.set("off", forKey: SettingsKey.scoped(LiveTVViewSettingsStore.deduplicateChannelsKey, namespace: "profile-a"))
        defaults.set(123, forKey: SettingsKey.scoped(LiveTVViewSettingsStore.providerPriorityKey, namespace: "profile-a"))
        let malformed = LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load()
        XCTAssertTrue(malformed.deduplicateChannels, "Malformed deduplicate value falls back to default ON")
        XCTAssertEqual(malformed.providerPriority, [])
    }

    func testGuideDisplayPersistsForEachProfileAndIgnoresUnknownValues() {
        let defaults = makeDefaults()
        let store = LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a")
        var settings = store.load()
        settings.guideDisplay = .channelList
        store.save(settings)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().guideDisplay, .channelList)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-b").load().guideDisplay, .guide)
        defaults.set("grid", forKey: SettingsKey.scoped(LiveTVViewSettingsStore.guideDisplayKey, namespace: "profile-a"))
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().guideDisplay, .guide)
    }

    func testGuideWallpaperPersistsForEachProfileAndIgnoresUnknownValues() {
        let defaults = makeDefaults()
        let store = LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a")
        XCTAssertEqual(LiveTVGuideWallpaperChoice.allCases.count, 7, "Rotate and six wallpapers")
        for choice in LiveTVGuideWallpaperChoice.allCases {
            var settings = store.load()
            settings.guideWallpaper = choice
            store.save(settings)
            XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().guideWallpaper, choice)
        }
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-b").load().guideWallpaper, .rotate)
        defaults.set("beach", forKey: SettingsKey.scoped(LiveTVViewSettingsStore.guideWallpaperKey, namespace: "profile-a"))
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().guideWallpaper, .rotate)
    }

    func testGuideDensityPersistsForEachProfileAndIgnoresUnknownValues() {
        let defaults = makeDefaults()
        let store = LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a")
        var settings = store.load()
        settings.guideDensity = .normal
        store.save(settings)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().guideDensity, .normal)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-b").load().guideDensity, .dense)
        defaults.set("compact", forKey: SettingsKey.scoped(LiveTVViewSettingsStore.guideDensityKey, namespace: "profile-a"))
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().guideDensity, .dense)
    }

    func testChannelFilterStylePersistsForEachProfileAndIgnoresUnknownValues() {
        let defaults = makeDefaults()
        let store = LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a")
        var settings = store.load()
        settings.channelFilterStyle = .providerGroups
        store.save(settings)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().channelFilterStyle, .providerGroups)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-b").load().channelFilterStyle, .favouriteFilters)
        defaults.set("tags", forKey: SettingsKey.scoped(LiveTVViewSettingsStore.channelFilterStyleKey, namespace: "profile-a"))
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().channelFilterStyle, .favouriteFilters)
    }

    func testGuideUpdateIntervalPersistsForEachProfileAndIgnoresUnknownValues() {
        let defaults = makeDefaults()
        for (namespace, interval) in [("profile-a", LiveTVGuideUpdateInterval.off), ("profile-b", .hourly)] {
            let store = LiveTVViewSettingsStore(defaults: defaults, namespace: namespace)
            var settings = store.load()
            settings.guideUpdateInterval = interval
            store.save(settings)
        }
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().guideUpdateInterval, .off)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-b").load().guideUpdateInterval, .hourly)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults).load().guideUpdateInterval, .twelveHours)
        XCTAssertNil(LiveTVGuideUpdateInterval.off.seconds)
        XCTAssertEqual(LiveTVGuideUpdateInterval.daily.seconds, 86_400)

        defaults.set(5, forKey: SettingsKey.scoped(LiveTVViewSettingsStore.guideUpdateIntervalKey, namespace: "profile-a"))
        XCTAssertEqual(
            LiveTVViewSettingsStore(defaults: defaults, namespace: "profile-a").load().guideUpdateInterval, .twelveHours
        )
    }

    func testAllValuesRoundTripAcrossStoreInstances() {
        let defaults = makeDefaults()
        let settings = LiveTVViewSettings(
            sortByName: true,
            autoPreview: false,
            keepWatchingWhileBrowsing: true,
            wifiOnly: true,
            showsRecentChannels: false,
            hasChosenAutoPreview: true,
            startsWithCategories: false,
            guideUpdateInterval: .threeHours
        )

        LiveTVViewSettingsStore(defaults: defaults).save(settings)
        let reopened = LiveTVViewSettingsStore(defaults: defaults)

        XCTAssertEqual(reopened.load(), settings)
    }

    func testPreviewChoicePersistsIndependentlyForEachProfile() {
        let defaults = makeDefaults()
        for enabled in [false, true] {
            let namespace = "profile-\(enabled)"
            let store = LiveTVViewSettingsStore(defaults: defaults, namespace: namespace)
            var settings = store.load()
            settings.chooseAutoPreview(enabled)
            store.save(settings)
            let reopened = LiveTVViewSettingsStore(defaults: defaults, namespace: namespace).load()
            XCTAssertTrue(reopened.hasChosenAutoPreview)
            XCTAssertEqual(reopened.autoPreview, enabled)
            XCTAssertEqual(reopened.allowsAutomaticPreview, enabled)
        }

        XCTAssertFalse(LiveTVViewSettingsStore(defaults: defaults).load().hasChosenAutoPreview)
        XCTAssertFalse(LiveTVViewSettingsStore(defaults: defaults).load().allowsAutomaticPreview)
    }

    func testCategoryEntryDefaultsApplyToExistingProfilesAndGuideChoiceIsIsolated() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: LiveTVViewSettingsStore.sortByNameKey)
        let primary = LiveTVViewSettingsStore(defaults: defaults)
        let secondary = LiveTVViewSettingsStore(defaults: defaults, namespace: "secondary")
        XCTAssertTrue(primary.load().startsWithCategories)
        XCTAssertTrue(secondary.load().startsWithCategories)
        var settings = secondary.load()
        settings.startsWithCategories = false
        secondary.save(settings)
        XCTAssertFalse(LiveTVViewSettingsStore(defaults: defaults, namespace: "secondary").load().startsWithCategories)
        XCTAssertTrue(primary.load().startsWithCategories)
        XCTAssertTrue(primary.load().sortByName)
        settings.sortByName = false
        secondary.save(settings)
        XCTAssertFalse(secondary.load().startsWithCategories)
    }

    func testAChoiceForTheEarlierGuideStartsOverBehindTheGuideOnce() {
        for (enabled, style) in [(true, LiveTVPreviewStyle.topRight), (false, .off)] {
            let defaults = makeDefaults()
            defaults.set(enabled, forKey: "com.plozz.liveTV.view.autoPreview")
            defaults.set(style.rawValue, forKey: "com.plozz.liveTV.view.previewStyle")
            defaults.set(true, forKey: "com.plozz.liveTV.view.hasChosenPreviewStyle")
            var settings = LiveTVViewSettingsStore(defaults: defaults).load()
            XCTAssertEqual(settings.previewStyle, .behindGuide)
            settings.choosePreviewStyle(style)
            LiveTVViewSettingsStore(defaults: defaults).save(settings)
            XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults).load().previewStyle, style, "Chosen again, it stays.")
        }
    }

    func testLegacyPreviewValuesArePreservedButDoNotImplyAChoice() {
        let defaults = makeDefaults()
        for enabled in [false, true] {
            defaults.set(enabled, forKey: LiveTVViewSettingsStore.autoPreviewKey)
            let store = LiveTVViewSettingsStore(defaults: defaults)
            var settings = store.load()
            XCTAssertEqual(settings.autoPreview, enabled)
            XCTAssertFalse(settings.hasChosenAutoPreview)
            XCTAssertFalse(settings.allowsAutomaticPreview)
            settings.sortByName.toggle()
            store.save(settings)
            XCTAssertFalse(store.load().hasChosenAutoPreview, "A filter save is not preview consent")
            XCTAssertFalse(store.load().allowsAutomaticPreview)
        }
    }

    func testUpgradedProfilesNeedAnExplicitStyleChoiceEvenIfAnOlderBuildSavedAStyle() {
        let upgrades: [(enabled: Bool, style: LiveTVPreviewStyle?)] = [
            (true, nil), (false, nil), (true, .behindGuide), (true, .topRight), (false, .off)
        ]
        for (enabled, legacyStyle) in upgrades {
            let defaults = makeDefaults()
            defaults.set(true, forKey: "com.plozz.liveTV.view.hasChosenAutoPreview")
            defaults.set(enabled, forKey: LiveTVViewSettingsStore.autoPreviewKey)
            defaults.set(legacyStyle?.rawValue, forKey: LiveTVViewSettingsStore.previewStyleKey)
            let store = LiveTVViewSettingsStore(defaults: defaults)
            var settings = store.load()
            XCTAssertFalse(settings.hasChosenAutoPreview)
            XCTAssertFalse(settings.allowsAutomaticPreview)
            settings.favoritesOnly = true
            store.save(settings)
            settings = store.load()
            XCTAssertEqual(settings.previewStyle, legacyStyle ?? (enabled ? .behindGuide : .off))
            XCTAssertFalse(settings.hasChosenAutoPreview)
            settings.choosePreviewStyle(.topRight)
            store.save(settings)
            let reopened = LiveTVViewSettingsStore(defaults: defaults).load()
            XCTAssertTrue(reopened.hasChosenAutoPreview)
            XCTAssertEqual(reopened.previewStyle, .topRight)
        }
    }

    func testUnrelatedSettingsSavePreservesAnExplicitChoice() {
        let store = LiveTVViewSettingsStore(defaults: makeDefaults())
        var settings = store.load()
        settings.chooseAutoPreview(true)
        store.save(settings)
        settings = store.load()
        settings.sortByName = true
        store.save(settings)
        XCTAssertTrue(store.load().hasChosenAutoPreview)
        XCTAssertTrue(store.load().allowsAutomaticPreview)
        settings.chooseAutoPreview(false)
        store.save(settings)
        XCTAssertTrue(store.load().hasChosenAutoPreview)
        XCTAssertFalse(store.load().allowsAutomaticPreview)
    }

    func testNamespacesIsolateProfilesAndKeepDefaultProfileUnscoped() {
        let defaults = makeDefaults()
        let primaryProfile = Profile(id: ProfileStore.defaultProfileID, name: "Primary")
        let secondaryProfile = Profile(id: "profile-secondary", name: "Secondary")
        let primaryNamespace = primaryProfile.settingsNamespace(
            isDefault: primaryProfile.id == ProfileStore.defaultProfileID
        )
        let secondaryNamespace = secondaryProfile.settingsNamespace(
            isDefault: secondaryProfile.id == ProfileStore.defaultProfileID
        )
        let primary = LiveTVViewSettingsStore(
            defaults: defaults,
            namespace: primaryNamespace
        )
        let secondary = LiveTVViewSettingsStore(
            defaults: defaults,
            namespace: secondaryNamespace
        )

        primary.save(LiveTVViewSettings(sortByName: true, autoPreview: false))
        secondary.save(LiveTVViewSettings(keepWatchingWhileBrowsing: true, wifiOnly: true))

        XCTAssertEqual(
            primary.load(),
            LiveTVViewSettings(sortByName: true, autoPreview: false)
        )
        XCTAssertEqual(
            secondary.load(),
            LiveTVViewSettings(keepWatchingWhileBrowsing: true, wifiOnly: true)
        )
        XCTAssertEqual(
            defaults.object(forKey: LiveTVViewSettingsStore.sortByNameKey) as? Bool,
            true
        )
        XCTAssertEqual(
            defaults.object(
                forKey: SettingsKey.scoped(
                    LiveTVViewSettingsStore.wifiOnlyKey,
                    namespace: secondaryNamespace
                )
            ) as? Bool,
            true
        )
        XCTAssertEqual(
            defaults.object(forKey: LiveTVViewSettingsStore.keepWatchingWhileBrowsingKey) as? Bool,
            false
        )
        XCTAssertEqual(
            defaults.object(forKey: SettingsKey.scoped(
                LiveTVViewSettingsStore.keepWatchingWhileBrowsingKey, namespace: secondaryNamespace
            )) as? Bool,
            true
        )
    }

    func testSettingsAreStoredAsTypedBooleans() {
        let defaults = makeDefaults()
        LiveTVViewSettingsStore(defaults: defaults).save(
            LiveTVViewSettings(
                sortByName: true,
                autoPreview: false,
                keepWatchingWhileBrowsing: true
            )
        )

        XCTAssertEqual(defaults.object(forKey: LiveTVViewSettingsStore.sortByNameKey) as? Bool, true)
        XCTAssertEqual(defaults.object(forKey: LiveTVViewSettingsStore.autoPreviewKey) as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: LiveTVViewSettingsStore.keepWatchingWhileBrowsingKey) as? Bool, true)
    }

    func testLegacySettingsKeepTheirValuesAndFollowFocusAfterWatching() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: LiveTVViewSettingsStore.sortByNameKey)
        defaults.set(false, forKey: LiveTVViewSettingsStore.autoPreviewKey)

        XCTAssertEqual(
            LiveTVViewSettingsStore(defaults: defaults).load(),
            LiveTVViewSettings(sortByName: true, autoPreview: false)
        )
        XCTAssertNil(defaults.object(forKey: LiveTVViewSettingsStore.keepWatchingWhileBrowsingKey))
    }

    func testLegacySecondaryProfileDoesNotInheritPrimaryPostWatchPreference() {
        let defaults = makeDefaults()
        LiveTVViewSettingsStore(defaults: defaults).save(
            LiveTVViewSettings(keepWatchingWhileBrowsing: true)
        )
        let namespace = "legacy-secondary"
        defaults.set(true, forKey: SettingsKey.scoped(
            LiveTVViewSettingsStore.sortByNameKey, namespace: namespace
        ))

        XCTAssertEqual(
            LiveTVViewSettingsStore(defaults: defaults, namespace: namespace).load(),
            LiveTVViewSettings(sortByName: true)
        )
    }

    func testCellularIsAllowedByDefaultForEveryProfileAndWifiOnlyIsScoped() {
        let defaults = makeDefaults()
        let primary = LiveTVViewSettingsStore(defaults: defaults)
        let child = LiveTVViewSettingsStore(defaults: defaults, namespace: "child")
        XCTAssertFalse(primary.load().wifiOnly)
        XCTAssertFalse(child.load().wifiOnly)
        child.save(LiveTVViewSettings(wifiOnly: true))
        XCTAssertTrue(LiveTVViewSettingsStore(defaults: defaults, namespace: "child").load().wifiOnly)
        XCTAssertFalse(primary.load().wifiOnly)
        child.save(LiveTVViewSettings(wifiOnly: false))
        XCTAssertFalse(child.load().wifiOnly)
    }

    func testMalformedWifiOnlyDoesNotChangeCellularDefault() {
        let defaults = makeDefaults()
        defaults.set("wifi", forKey: LiveTVViewSettingsStore.wifiOnlyKey)
        XCTAssertFalse(LiveTVViewSettingsStore(defaults: defaults).load().wifiOnly)
    }

    func testInvalidPostWatchValueFallsBackWithoutDiscardingExistingSettings() {
        let defaults = makeDefaults()
        defaults.set("keep-watching", forKey: LiveTVViewSettingsStore.keepWatchingWhileBrowsingKey)
        defaults.set(false, forKey: LiveTVViewSettingsStore.autoPreviewKey)
        defaults.set(true, forKey: LiveTVViewSettingsStore.sortByNameKey)

        XCTAssertEqual(
            LiveTVViewSettingsStore(defaults: defaults).load(),
            LiveTVViewSettings(sortByName: true, autoPreview: false)
        )
    }

    func testPostWatchPreferenceCanBeTurnedOffWithoutChangingAutoPreview() {
        let defaults = makeDefaults()
        let store = LiveTVViewSettingsStore(defaults: defaults)
        store.save(LiveTVViewSettings(autoPreview: false, keepWatchingWhileBrowsing: true))
        var settings = store.load()
        settings.keepWatchingWhileBrowsing = false
        store.save(settings)

        XCTAssertEqual(
            LiveTVViewSettingsStore(defaults: defaults).load(),
            LiveTVViewSettings(autoPreview: false)
        )
    }

    @MainActor
    func testRecordedLegacyOwnerUsesTheSameNamespaceAsTheLiveDestination() {
        let defaults = makeDefaults()
        let profileStore = ProfileStore(defaults: defaults)
        let owner = Profile(id: "imported-owner", name: "Owner", createdAt: Date(timeIntervalSince1970: 0))
        profileStore.saveProfiles([owner])
        let profiles = ProfilesModel(store: profileStore)
        XCTAssertEqual(profiles.activeProfileID, owner.id)
        XCTAssertNil(profiles.activeNamespace)
        let settings = LiveTVViewSettings(sortByName: true, autoPreview: false)
        LiveTVViewSettingsStore(defaults: defaults, namespace: profiles.activeNamespace).save(settings)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults).load(), settings)
        XCTAssertEqual(LiveTVViewSettingsStore(defaults: defaults, namespace: owner.id).load(), LiveTVViewSettings())
    }
}
