import XCTest
@testable import CoreModels

@MainActor
final class CrashReportingConsentDefaultTests: XCTestCase {
    func testShareUsageKeepsTheTotalAndOnlyCountsRecognizedShareProtocols() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: defaults))
        model.isEnabled = true
        let insights = CommunityInsights(defaults: defaults, ready: true, observeLifecycle: false) { _, _ in XCTFail(); return nil }
        insights.setActive(true)
        for scheme in ["smb", "http", "https", "nfs", "sftp", "ftp", "ftps", "unknown"] {
            insights.source(.mediaShare, transport: MediaShareTransportKind(mediaShareScheme: scheme))
        }
        insights.source(.plex, transport: .webDAV)
        let preview = try XCTUnwrap(insights.preview)
        let batch = try JSONDecoder().decode(CommunityInsights.Batch.self, from: Data(preview.utf8))
        XCTAssertEqual(batch.counts, ["mediaShare": 8, "smb": 1, "webDAV": 2, "nfs": 1,
                                      "sftp": 1, "ftp": 2, "plex": 1])
    }

    func testWeeklyCountersRequirePolicyAndConsentAndClearOnRevocation() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: defaults))
        let insights = CommunityInsights(defaults: defaults, ready: true, observeLifecycle: false) { _, _ in XCTFail(); return nil }
        insights.setActive(true)
        insights.record(.music)
        model.isEnabled = true
        let unready = CommunityInsights(defaults: defaults, ready: false, observeLifecycle: false) { _, _ in XCTFail(); return nil }
        unready.setActive(true)
        unready.record(.video)
        XCTAssertNil(insights.preview)
        for _ in 0..<25 { insights.record(.video) }
        let preview = try XCTUnwrap(insights.preview)
        let batch = try JSONDecoder().decode(CommunityInsights.Batch.self, from: Data(preview.utf8))
        XCTAssertEqual(batch.counts, ["video": 20])
        model.isEnabled = false
        model.isEnabled = true
        XCTAssertNil(insights.preview)
    }

    func testRolloverSendsOnlyOneClosedWeekWithoutHistoryOrIdentity() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: defaults))
        model.isEnabled = true
        var sent: [Data] = []
        let insights = CommunityInsights(defaults: defaults, ready: true, observeLifecycle: false) { data, done in
            sent.append(data)
            done(.succeeded)
            return nil
        }
        insights.setActive(true)
        let monday = Date(timeIntervalSince1970: 345600 + 604800 * 10)
        insights.record(.video, now: monday.addingTimeInterval(-1))
        XCTAssertTrue(sent.isEmpty)
        insights.record(.music, now: monday)
        insights.record(.music, now: monday)
        insights.record(.live, now: monday.addingTimeInterval(604800 * 2))
        XCTAssertEqual(sent.count, 1)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent.first)) as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["week", "platform", "first", "adopted", "counts", "newMonth"])
        XCTAssertEqual(payload["week"] as? Int, 9)
        XCTAssertEqual(payload["first"] as? Bool, true)
        XCTAssertEqual(payload["adopted"] as? [String], ["video"])
        XCTAssertEqual(payload["counts"] as? [String: Int], ["video": 1])
    }

    func testSameWeekFlushesThrottleSubsequentSendsRetryOfflineAndCapAtTwenty() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: defaults))
        model.isEnabled = true
        var sent: [Data] = []
        var nextOutcome: CommunityInsights.DeliveryOutcome = .retryableFailure
        let insights = CommunityInsights(defaults: defaults, ready: true, observeLifecycle: false) { data, done in
            sent.append(data)
            done(nextOutcome)
            return nil
        }
        insights.setActive(true)
        let t0 = Date(timeIntervalSince1970: 345600 + 604800 * 10 + 3600)

        for _ in 0..<15 { insights.record(.video, now: t0) }
        insights.record(.plex, now: t0)
        // Offline failure preserves first: true for retry
        insights.flush(now: t0)
        XCTAssertEqual(sent.count, 1)
        nextOutcome = .succeeded
        insights.flush(now: t0.addingTimeInterval(60))
        XCTAssertEqual(sent.count, 2)

        let firstPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: sent[1]) as? [String: Any])
        XCTAssertEqual(firstPayload["week"] as? Int, 10)
        XCTAssertEqual(firstPayload["first"] as? Bool, true)
        XCTAssertEqual(firstPayload["adopted"] as? [String], ["plex", "video"])
        XCTAssertEqual(firstPayload["counts"] as? [String: Int], ["plex": 1, "video": 15])

        // Subsequent activity within 12 hours is coalesced (throttled)
        for _ in 0..<10 { insights.record(.video, now: t0.addingTimeInterval(600)) }
        insights.record(.music, now: t0.addingTimeInterval(600))
        insights.flush(now: t0.addingTimeInterval(3600))
        XCTAssertEqual(sent.count, 2)

        // After 12 hours, delta flushes with first: false and 20-use cap respected (delta 5)
        insights.flush(now: t0.addingTimeInterval(13 * 3600))
        XCTAssertEqual(sent.count, 3)

        let secondPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: sent[2]) as? [String: Any])
        XCTAssertEqual(secondPayload["week"] as? Int, 10)
        XCTAssertEqual(secondPayload["first"] as? Bool, false)
        XCTAssertEqual(secondPayload["adopted"] as? [String], ["music"])
        XCTAssertEqual(secondPayload["counts"] as? [String: Int], ["music": 1, "video": 5])

        // Further uses past 20 produce no delta; rollover sends remaining un-flushed new metric only
        insights.record(.live, now: t0.addingTimeInterval(14 * 3600))
        let nextWeek = Date(timeIntervalSince1970: 345600 + 604800 * 11 + 60)
        insights.flush(now: nextWeek)
        XCTAssertEqual(sent.count, 4)
        let rolloverPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: sent[3]) as? [String: Any])
        XCTAssertEqual(rolloverPayload["week"] as? Int, 10)
        XCTAssertEqual(rolloverPayload["first"] as? Bool, false)
        XCTAssertEqual(rolloverPayload["adopted"] as? [String], ["live"])
        XCTAssertEqual(rolloverPayload["counts"] as? [String: Int], ["live": 1])
        XCTAssertNil(insights.preview)
    }

    func testOpeningWithoutUsingAFeatureCountsOncePerWeekAndMonth() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: defaults))
        var sent: [[String: Any]] = []
        var outcome = CommunityInsights.DeliveryOutcome.retryableFailure
        let insights = CommunityInsights(defaults: defaults, ready: true, observeLifecycle: false) { data, done in
            sent.append((try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:])
            done(outcome)
            return nil
        }
        insights.setActive(true)
        func visit(_ date: String) throws {
            let now = try XCTUnwrap(ISO8601DateFormatter().date(from: date + "T12:00:00Z"))
            insights.open(now: now)
            insights.flush(now: now)
        }
        try visit("2027-01-25")
        XCTAssertTrue(sent.isEmpty, "No consent, no count.")

        model.isEnabled = true
        try visit("2027-01-25")
        outcome = .succeeded
        try visit("2027-01-25")
        try visit("2027-01-26")
        XCTAssertEqual(sent.map { $0["newMonth"] as? Bool }, [true, true], "An offline visit retries once.")
        XCTAssertEqual(sent.last?["first"] as? Bool, true)
        XCTAssertEqual(sent.last?["counts"] as? [String: Int], [:])

        // The month changes midweek, then the week changes midmonth.
        try visit("2027-02-01")
        try visit("2027-02-02")
        try visit("2027-02-08")
        try visit("2027-03-01")
        try visit("2027-03-31")
        try visit("2027-04-01")
        XCTAssertEqual(sent.dropFirst(2).map { $0["first"] as? Bool }, [true, true, true, true, false])
        XCTAssertEqual(sent.dropFirst(2).map { $0["newMonth"] as? Bool }, [true, false, true, false, true])

        model.isEnabled = false
        XCTAssertNil(defaults.object(forKey: "community.month"))
        XCTAssertNil(insights.preview)
    }

    func testFeatureUsedAfterAnOpenOnlyReportIsNotHeldBack() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: defaults)).isEnabled = true
        var sent = 0
        let insights = CommunityInsights(defaults: defaults, ready: true, observeLifecycle: false) { _, done in
            sent += 1
            done(.succeeded)
            return nil
        }
        insights.setActive(true)
        let now = Date(timeIntervalSince1970: 345600 + 604800 * 10 + 3600)
        insights.open(now: now)
        insights.flush(now: now)
        insights.record(.video, now: now.addingTimeInterval(60))
        insights.flush(now: now.addingTimeInterval(120))
        XCTAssertEqual(sent, 2)
    }

    func testLegacyBatchInDefaultsMigratesAndFlushesAsFirst() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: defaults))
        model.isEnabled = true

        #if os(macOS)
        let platform = "mac"
        #elseif os(tvOS)
        let platform = "tv"
        #else
        let platform = "iphone"
        #endif
        let currentWeek = Int(floor((Date().timeIntervalSince1970 - 345600) / 604800))
        let legacy = CommunityInsights.Batch(week: currentWeek, platform: platform, counts: ["video": 3])
        defaults.set(try JSONEncoder().encode(legacy), forKey: "community.weekly")

        var sent: [Data] = []
        let insights = CommunityInsights(defaults: defaults, ready: true, observeLifecycle: false) { data, done in
            sent.append(data)
            done(.succeeded)
            return nil
        }
        insights.setActive(true)
        XCTAssertEqual(sent.count, 1)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: sent[0]) as? [String: Any])
        XCTAssertEqual(payload["week"] as? Int, currentWeek)
        XCTAssertEqual(payload["first"] as? Bool, true)
        XCTAssertEqual(payload["adopted"] as? [String], ["video"])
        XCTAssertEqual(payload["counts"] as? [String: Int], ["video": 3])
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
