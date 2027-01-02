import XCTest
@testable import CoreModels

@MainActor
final class CrashReportingConsentDefaultTests: XCTestCase {
    private var insightsDefaults: UserDefaults!
    private var insightsSuite = ""
    private var reports: [CommunityInsights.Report] = []
    private var outcome = CommunityInsights.DeliveryOutcome.succeeded

    override func setUp() async throws {
        insightsSuite = UUID().uuidString
        insightsDefaults = UserDefaults(suiteName: insightsSuite)
        reports = []
        outcome = .succeeded
    }

    override func tearDown() async throws {
        insightsDefaults.removePersistentDomain(forName: insightsSuite)
    }

    private func consent(_ enabled: Bool) {
        CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: insightsDefaults)).isEnabled = enabled
    }

    private func makeInsights(ready: Bool = true) -> CommunityInsights {
        let insights = CommunityInsights(
            defaults: insightsDefaults, ready: ready, observeLifecycle: false
        ) { [unowned self] data, done in
            do { reports.append(try JSONDecoder().decode(CommunityInsights.Report.self, from: data)) }
            catch { XCTFail("Unreadable report: \(error)") }
            done(outcome)
            return nil
        }
        insights.setActive(true)
        return insights
    }

    private func noon(_ day: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: day + "T12:00:00Z"))
    }

    func testOnlyRecognizedShareProtocolsAreReported() throws {
        consent(true)
        let insights = makeInsights()
        for scheme in ["smb", "http", "unknown"] {
            insights.source(.mediaShare, transport: MediaShareTransportKind(mediaShareScheme: scheme))
        }
        insights.source(.plex, transport: .nfs)
        let preview = try JSONDecoder().decode(
            CommunityInsights.Report.self, from: Data(XCTUnwrap(insights.preview).utf8)
        )
        XCTAssertEqual(preview.weekly, ["mediaShare", "open", "plex", "smb", "webDAV"])
        XCTAssertEqual(preview.monthly, preview.weekly)
    }

    func testNothingIsKeptOrSentWithoutPolicyAndConsent() throws {
        let now = try noon("2027-01-25")
        let insights = makeInsights()
        insights.record(.music, now: now)
        insights.leave(now: now)
        consent(true)
        let unready = makeInsights(ready: false)
        unready.record(.video, now: now)
        unready.leave(now: now)
        XCTAssertNil(insights.preview)
        XCTAssertTrue(reports.isEmpty)

        insights.record(.video, now: now)
        XCTAssertNotNil(insights.preview)
        consent(false)
        consent(true)
        XCTAssertNil(insights.preview, "Turning sharing off clears what was pending.")
    }

    func testEachDeviceCountsOncePerFeaturePerWeekAndMonth() throws {
        consent(true)
        let insights = makeInsights()
        func visit(_ day: String, using metrics: CommunityInsights.Metric...) throws {
            let now = try noon(day)
            insights.open(now: now)
            for metric in metrics { insights.record(metric, now: now) }
            insights.leave(now: now)
        }
        let week = Int(floor((try noon("2027-01-25").timeIntervalSince1970 - 345600) / 604800))
        let january = 2027 * 12
        func report(_ weeks: Int, _ weekly: [String], _ months: Int, _ monthly: [String]) -> CommunityInsights.Report {
            .init(platform: reports[0].platform, week: week + weeks, weekly: weekly, month: january + months, monthly: monthly)
        }

        outcome = .retryableFailure
        try visit("2027-01-25", using: .video, .video, .video)
        outcome = .succeeded
        try visit("2027-01-25", using: .video)
        XCTAssertEqual(reports, Array(repeating: report(0, ["open", "video"], 0, ["open", "video"]), count: 2),
                       "An offline report is retried once, however often the feature was used.")
        reports = []

        try visit("2027-01-26", using: .video)
        XCTAssertTrue(reports.isEmpty)
        try visit("2027-01-27", using: .music)
        try visit("2027-02-01")
        try visit("2027-02-08", using: .music)
        try visit("2027-02-09", using: .music)
        XCTAssertEqual(reports, [
            report(0, ["music"], 0, ["music"]),
            report(1, ["open"], 1, ["open"]),
            report(2, ["music", "open"], 1, ["music"]),
        ])
    }

    func testMonthChangingMidweekDoesNotRecountTheWeek() throws {
        consent(true)
        let insights = makeInsights()
        try insights.leave(now: noon("2027-03-31"))
        try insights.leave(now: noon("2027-04-01"))
        XCTAssertEqual(reports.map(\.weekly), [["open"], []])
        XCTAssertEqual(reports.map(\.monthly), [["open"], ["open"]])
    }

    func testUnsentActivityIsReportedForTheWeekItHappenedButNotOnceStale() throws {
        consent(true)
        let insights = makeInsights()
        try insights.record(.video, now: noon("2027-01-25"))
        try insights.flush(now: noon("2027-02-01"))
        XCTAssertEqual(reports.map(\.weekly), [["open", "video"]])
        try insights.record(.live, now: noon("2027-02-01"))
        try insights.flush(now: noon("2027-04-20"))
        XCTAssertEqual(reports.count, 1)
    }

    func testActiveProfileSettingsAreReportedMonthlyWithoutTheirProfile() throws {
        consent(true)
        let profile = "kid-room"
        ThemeSettingsStore(defaults: insightsDefaults, namespace: profile).save(.dark)
        NavigationStyleSettingsStore(defaults: insightsDefaults, namespace: profile).save(.tabBar)
        var playback = PlaybackSettings.default
        playback.askBeforeResuming = true
        playback.externalPlayer = .init(player: .custom, customURLTemplate: "private://server")
        PlaybackSettingsStore(defaults: insightsDefaults, namespace: profile).save(playback)
        let insights = makeInsights()
        insights.observeSettings { [insightsDefaults] in .init(defaults: insightsDefaults!, namespace: profile) }
        let now = try noon("2027-01-25")
        insights.open(now: now)
        insights.flush(now: now)
        XCTAssertEqual(reports.last?.monthly, ["open"], "The profile may not be chosen yet.")
        insights.leave(now: now)
        let report = try XCTUnwrap(reports.last)
        XCTAssertEqual(report.weekly, [], "Settings are counted by month only.")
        XCTAssertTrue(Set(report.monthly).isSuperset(of: ["settings", "theme=dark", "ask-before-resuming"]))
        XCTAssertFalse(report.monthly.contains { $0.contains("private") || $0.contains(profile) })
        XCTAssertTrue(Set(report.monthly).isDisjoint(with: ["theme=system", "spoilers", "identify-songs"]))
        #if os(tvOS)
        XCTAssertTrue(report.monthly.contains("navigation-layout=tabBar"))
        XCTAssertFalse(report.monthly.contains { $0.hasPrefix("external-player") })
        #else
        XCTAssertFalse(report.monthly.contains { $0.hasPrefix("navigation-layout") })
        XCTAssertTrue(report.monthly.contains("external-player=other"))
        #endif
        insights.leave(now: now)
        XCTAssertEqual(reports.count, 2, "Unchanged settings aren't sent again.")
    }

    private func settings(iconName: String? = nil) -> [CommunityInsightsSetting] {
        CommunityInsightsSetting.all(
            defaults: insightsDefaults, namespace: nil, watchedLiveTV: true, iconName: iconName
        )
    }

    func testAnUntouchedProfileReportsNoChangedSettings() {
        let names = settings().compactMap(\.name)
        XCTAssertEqual(names.filter { !$0.contains("=") }, [])
        XCTAssertTrue(names.contains("theme=\(AppTheme.default.rawValue)"))
    }

    func testSettingNamesMatchSettingsSearchAndLeaveOutPersonalOnes() {
        let settings = settings()
        XCTAssertEqual(Set(settings.map(\.id)).count, settings.count)
        let devices: [(CommunityInsightsSetting.Devices, SettingsSearchEntry.Platform)] = [
            (.tv, .television), (.phone, .phone), (.tablet, .tablet),
        ]
        for setting in settings where setting.id != "skip-rules" {
            guard let entry = SettingsSearchCatalog.entry(id: setting.id) else {
                XCTFail("\(setting.id) isn't a setting"); continue
            }
            for (device, platform) in devices where setting.devices.contains(device) {
                XCTAssertTrue(entry.platform == nil || entry.platform == platform
                    || entry.platform == .mobile && platform != .television, "\(setting.id) isn't on \(platform)")
            }
        }
        let personal = ["language", "audio-language", "subtitle-language", "circadian-region", "external-template"]
        XCTAssertTrue(Set(settings.map(\.id)).isDisjoint(with: personal))
        XCTAssertFalse(settings.contains { $0.id.hasPrefix("profile-") || $0.id.hasPrefix("tracker-enabled") })
    }

    func testInstalledIconNamesMapToTheirChoice() {
        let icons = [nil, "Mascot", "Classic", "Retired"].map { name in
            settings(iconName: name).first { $0.id == "plozz-logo" }?.name
        }
        XCTAssertEqual(icons, ["default", "mascot", "classic", "default"].map { "plozz-logo=\($0)" })
    }

    func testLiveTVSettingsCountOnlyForViewersWhoWatched() throws {
        consent(true)
        let insights = makeInsights()
        insights.observeSettings { [insightsDefaults] in .init(defaults: insightsDefaults!, namespace: nil) }
        let now = try noon("2027-01-25")
        func live() -> [String] { reports.flatMap(\.monthly).filter { $0.hasPrefix("live-") || $0 == "channel-order" } }
        let store = LiveTVViewSettingsStore(defaults: insightsDefaults)
        var settings = store.load()
        settings.sortByName = true
        store.save(settings)

        insights.leave(now: now)
        XCTAssertEqual(live(), [])
        insights.record(.live, now: now)
        insights.leave(now: now)
        XCTAssertEqual(live(), ["channel-order"], "An untouched preview default isn't a choice.")

        settings.choosePreviewStyle(.topRight)
        store.save(settings)
        insights.leave(now: now)
        #if os(tvOS)
        XCTAssertEqual(live(), ["channel-order", "live-auto-preview=topRight"])
        #endif
    }

    func testUpdatingMidweekDoesNotRecountAnEarlierVersionsReport() throws {
        consent(true)
        let insights = makeInsights()
        insights.open()
        let current = try JSONDecoder().decode(
            CommunityInsights.Report.self, from: Data(XCTUnwrap(insights.preview).utf8)
        )
        insightsDefaults.removeObject(forKey: "community.active")
        insightsDefaults.set(Data("""
        {"week":\(current.week),"platform":"\(current.platform)","counts":{"video":3,"plex":1},\
        "sent":{"video":2},"announced":true}
        """.utf8), forKey: "community.weekly")
        insights.leave()
        XCTAssertEqual(reports.last?.weekly, ["plex"])
        XCTAssertEqual(reports.last?.monthly, ["open"])
        XCTAssertNil(insightsDefaults.object(forKey: "community.weekly"))
    }

    func testAppreciationRequiresThreeSessionsAndIsConsumedOnce() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for index in 1...5 {
            Appreciation.completedSession(defaults: defaults)
            XCTAssertEqual(Appreciation.consume(defaults: defaults), index == 3)
        }
    }

    private final class MemoryStore: CrashReportingSettingsStoring, @unchecked Sendable {
        private var stored: CrashReportingSettings?
        init(stored: CrashReportingSettings?) { self.stored = stored }
        func load() -> CrashReportingSettings { stored ?? .default }
        func loadStored() -> CrashReportingSettings? { stored }
        func save(_ settings: CrashReportingSettings) { stored = settings }
    }

    func testNewInstallRequiresConsentAndStartsDisabled() {
        let model = CrashReportingSettingsModel(store: MemoryStore(stored: nil))
        XCTAssertTrue(model.needsConsent)
        XCTAssertFalse(model.isEnabled)
    }

    func testEveryLegacyPreferenceRequiresANewChoice() throws {
        for enabled in [false, true] {
            let data = Data("{\"isEnabled\":\(enabled)}".utf8)
            let legacy = try JSONDecoder().decode(CrashReportingSettings.self, from: data)
            let store = MemoryStore(stored: legacy)
            let model = CrashReportingSettingsModel(store: store)
            XCTAssertTrue(model.needsConsent)
            XCTAssertFalse(model.isEnabled, "Legacy beta defaults cannot authorize reporting.")
            XCTAssertEqual(store.loadStored(), legacy, "Merely opening the prompt is not a choice.")
        }
    }

    func testVersionOneOnlyPromptsPriorParticipantsAndNeverAuthorizesReporting() {
        for enabled in [false, true] {
            let previous = CrashReportingSettings(isEnabled: enabled, consentVersion: 1)
            let store = MemoryStore(stored: previous)
            let model = CrashReportingSettingsModel(store: store)
            XCTAssertEqual(model.needsConsent, enabled)
            XCTAssertEqual(model.diagnosticsHaveChanged, enabled)
            XCTAssertFalse(model.isEnabled)
            XCTAssertEqual(store.loadStored(), previous)
            model.isEnabled = false
            XCTAssertFalse(CrashReportingSettingsModel(store: store).needsConsent)
        }
    }

    func testDefaultIsNotPersistedUntilUserChoosesSomething() {
        let store = MemoryStore(stored: nil)
        _ = CrashReportingSettingsModel(store: store)
        XCTAssertNil(store.loadStored())
    }

    func testEitherChoicePersistsAndDoesNotAskAgainAfterRelaunch() {
        for enabled in [false, true] {
            let store = MemoryStore(stored: nil)
            let model = CrashReportingSettingsModel(store: store)
            model.isEnabled = enabled
            XCTAssertEqual(model.isEnabled, enabled)
            XCTAssertFalse(model.needsConsent)
            XCTAssertEqual(store.loadStored(), CrashReportingSettings(
                isEnabled: enabled,
                consentVersion: CrashReportingSettings.currentConsentVersion
            ))

            let relaunched = CrashReportingSettingsModel(store: store)
            XCTAssertFalse(relaunched.needsConsent)
            XCTAssertEqual(relaunched.isEnabled, enabled)
        }
    }

    func testSettingsCanWithdrawAndRestoreConsentWithoutAnotherStartupPrompt() {
        let store = MemoryStore(stored: nil)
        let model = CrashReportingSettingsModel(store: store)
        for enabled in [true, false, true] {
            model.isEnabled = enabled
            let restored = CrashReportingSettingsModel(store: store)
            XCTAssertEqual(restored.isEnabled, enabled)
            XCTAssertFalse(restored.needsConsent)
        }
    }

    func testUnknownConsentVersionsFailClosed() {
        for version in [0, CrashReportingSettings.currentConsentVersion + 1] {
            let model = CrashReportingSettingsModel(store: MemoryStore(stored: .init(
                isEnabled: true, consentVersion: version
            )))
            XCTAssertFalse(model.isEnabled)
            XCTAssertTrue(model.needsConsent)
        }
    }

    func testConsentRoundTripsThroughDeviceStore() throws {
        let name = "CrashReportingConsentDefaultTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = CrashReportingSettingsStore(defaults: defaults)
        let model = CrashReportingSettingsModel(store: store)
        model.isEnabled = false
        let restored = CrashReportingSettingsModel(
            store: CrashReportingSettingsStore(defaults: defaults)
        )
        XCTAssertFalse(restored.isEnabled)
        XCTAssertFalse(restored.needsConsent)
    }

    func testBetaChannelsReportBeta() {
        XCTAssertTrue(AppReleaseChannel.debug.isBeta)
        XCTAssertTrue(AppReleaseChannel.testflight.isBeta)
        XCTAssertFalse(AppReleaseChannel.production.isBeta)
    }

    func testCrashReportEnvironmentMatchesDistributionChannel() {
        XCTAssertEqual(AppReleaseChannel.debug.crashReportEnvironment, "debug")
        XCTAssertEqual(AppReleaseChannel.testflight.crashReportEnvironment, "testflight")
        XCTAssertEqual(AppReleaseChannel.production.crashReportEnvironment, "production")
    }

    func testPromotingTheSameArchiveChangesBetaGatesNotConsent() throws {
        let tester = try XCTUnwrap(InstallChannel(archive: .testflight, receipt: "sandboxReceipt").resolved)
        let storeInstall = try XCTUnwrap(InstallChannel(archive: .testflight, receipt: "receipt").resolved)
        XCTAssertTrue(tester.isBeta)
        XCTAssertFalse(storeInstall.isBeta)
        XCTAssertEqual(storeInstall.crashReportEnvironment, "production")

        for enabled in [false, true] {
            let store = MemoryStore(stored: nil)
            CrashReportingSettingsModel(store: store).isEnabled = enabled
            let promoted = CrashReportingSettingsModel(store: store)
            XCTAssertEqual(promoted.isEnabled, enabled)
            XCTAssertFalse(promoted.needsConsent)
            XCTAssertEqual(tester.isBeta && promoted.isEnabled, enabled)
            XCTAssertFalse(storeInstall.isBeta && promoted.isEnabled)
        }
    }

    func testReceiptlessArchivesUseVerifiedInstallNotBuildLane() {
        for archive in [AppReleaseChannel.testflight, .production] {
            for verified in [AppReleaseChannel.testflight, .production] {
                let install = InstallChannel(archive: archive, receipt: nil)
                XCTAssertNil(install.resolved)
                install.finish(verifiedChannel: verified)
                XCTAssertEqual(install.resolved, verified)
                install.finish(verifiedChannel: nil)
                XCTAssertEqual(install.resolved, verified)
            }
        }
    }

    func testUnavailableInstallEvidenceFailsClosedEvenIfSandboxReplyArrivesLate() {
        let install = InstallChannel(archive: .testflight, receipt: "unrecognized")
        install.finish(verifiedChannel: nil)
        install.finish(verifiedChannel: .testflight)
        XCTAssertEqual(install.resolved, .production)
        XCTAssertEqual(InstallChannel(archive: nil, receipt: nil).resolved, .production)
    }

    func testBakedChannelIsParsedCaseInsensitively() {
        XCTAssertEqual(AppReleaseChannel.baked("testflight"), .testflight)
        XCTAssertEqual(AppReleaseChannel.baked("TestFlight"), .testflight)
        XCTAssertEqual(AppReleaseChannel.baked("  production \n"), .production)
        XCTAssertEqual(AppReleaseChannel.baked("debug"), .debug)
    }

    func testAbsentOrUnresolvedBakeYieldsNoAnswer() {
        XCTAssertNil(AppReleaseChannel.baked(nil))
        XCTAssertNil(AppReleaseChannel.baked(""))
        XCTAssertNil(AppReleaseChannel.baked("   "))
        XCTAssertNil(AppReleaseChannel.baked("$(PLOZZ_RELEASE_CHANNEL)"))
        XCTAssertNil(AppReleaseChannel.baked("nonsense"))
    }

    func testLegacySettingsWithoutTheRetiredMarkerStillDecode() throws {
        let legacy = Data(#"{"isEnabled":false}"#.utf8)
        let decoded = try JSONDecoder().decode(CrashReportingSettings.self, from: legacy)
        XCTAssertFalse(decoded.isEnabled, "an explicit opt-out must survive the migration")
        XCTAssertNil(decoded.consentVersion)
    }

    func testLegacyTestingMarkerIsIgnoredWithoutLosingConsent() throws {
        let legacy = Data(#"{"isEnabled":true,"isMaintainerDevice":true}"#.utf8)
        let decoded = try JSONDecoder().decode(CrashReportingSettings.self, from: legacy)
        XCTAssertTrue(decoded.isEnabled)
        XCTAssertNil(decoded.consentVersion)
    }
}
