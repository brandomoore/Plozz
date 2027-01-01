import CoreModels
import CoreNetworking
import XCTest

@testable import FeaturePlayback

private actor FakeSpeaker: SonosControlling {
    var live: SonosLiveState
    private(set) var writes: [SonosPlaybackChange] = []
    private(set) var reads = 0
    private let delay: Duration
    private var isUnreachable = false

    init(_ live: SonosLiveState, delay: Duration = .zero) {
        self.live = live
        self.delay = delay
    }

    func state(of player: SonosPlayer) async throws -> SonosLiveState {
        reads += 1
        try await Task.sleep(for: delay)
        if isUnreachable { throw URLError(.timedOut) }
        return live
    }

    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {
        try await Task.sleep(for: delay)
        if isUnreachable { throw URLError(.timedOut) }
        writes.append(SonosPlaybackChange(setting: setting, value: value))
        switch setting {
        case .volume: live.volume = value
        case .nightMode: live.nightMode = value == 1
        case .subLevel: live.subLevel = value
        default: break
        }
    }

    func setVolume(_ value: Int) { live.volume = value }
    func setUnreachable(_ value: Bool) { isUnreachable = value }
}

private final class MemoryProfiles: SonosSoundProfilesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var profiles: SonosSoundProfiles
    init(_ profiles: SonosSoundProfiles) { self.profiles = profiles }
    func load() -> SonosSoundProfiles { lock.withLock { profiles } }
    func save(_ profiles: SonosSoundProfiles) { lock.withLock { self.profiles = profiles } }
}

private func speaker(volume: Int = 12, night: Bool = false, sub: Int = 0) -> SonosLiveState {
    SonosLiveState(
        volume: volume, isMuted: false, nightMode: night, speechEnhancement: false,
        surroundLevel: 0, subLevel: sub, format: "Dolby Atmos"
    )
}

private let livingRoom = SonosPlayer(
    id: "RINCON_1", roomName: "Living Room", modelName: "Arc Ultra", host: "192.0.2.10:1400",
    isHomeTheater: true, groupMembers: []
)

private let nightProfile = [
    SonosPlaybackChange(setting: .nightMode, value: 1),
    SonosPlaybackChange(setting: .subLevel, value: -4),
    SonosPlaybackChange(setting: .volume, value: 20),
]

final class SonosBarScaleTests: XCTestCase {
    func testSpeakerCapScalesTheWholeSlider() {
        let scale = SonosBarScale(75)
        XCTAssertEqual(scale.position(100), 0.75)
        XCTAssertEqual(scale.position(50), 0.375)
        XCTAssertEqual(scale.position(0), 0)
        XCTAssertEqual(SonosBarScale(nil).position(100), 1)
        XCTAssertEqual(SonosBarScale(100).position(50), 0.5)
    }
}

final class SonosProfileLayerTests: XCTestCase {
    func testVolumeIsOnlyEverLowered() {
        var layer = SonosProfileLayer()
        XCTAssertTrue(layer.plan([SonosPlaybackChange(setting: .volume, value: 20)], state: speaker(volume: 12)).isEmpty)
        XCTAssertTrue(layer.isEmpty)
        let writes = layer.plan([SonosPlaybackChange(setting: .volume, value: 20)], state: speaker(volume: 35))
        XCTAssertEqual(writes, [SonosPlaybackChange(setting: .volume, value: 20)])
        XCTAssertEqual(layer.originals[.volume], 35)
    }

    func testUnchangedSettingsAreNotWrittenAndOriginalsAreKept() {
        var layer = SonosProfileLayer()
        let first = layer.plan(nightProfile, state: speaker(volume: 12, night: true, sub: 0))
        XCTAssertEqual(first.map(\.setting), [.subLevel])
        _ = layer.plan([SonosPlaybackChange(setting: .subLevel, value: -6)], state: speaker(sub: -4))
        XCTAssertEqual(layer.originals[.subLevel], 0, "the first original wins")
    }

    func testASettingTheSpeakerDidNotReportIsLeftAlone() {
        var layer = SonosProfileLayer()
        let writes = layer.plan([SonosPlaybackChange(setting: .bass, value: 5)], state: speaker())
        XCTAssertTrue(writes.isEmpty, "there would be nothing to put back")
        XCTAssertTrue(layer.isEmpty)
    }

    func testRestoreLeavesAVolumeTheUserMovedAlone() {
        var layer = SonosProfileLayer()
        _ = layer.plan(nightProfile, state: speaker(volume: 30))
        let untouched = layer.restorePlan(state: speaker(volume: 20), isFresh: true)
        XCTAssertTrue(untouched.contains(SonosPlaybackChange(setting: .volume, value: 30)))
        let moved = layer.restorePlan(state: speaker(volume: 15, night: true), isFresh: true)
        XCTAssertFalse(moved.contains { $0.setting == .volume })
        XCTAssertTrue(moved.contains(SonosPlaybackChange(setting: .nightMode, value: 0)))
    }

    func testRestoreNeverRaisesVolumeFromStaleOrMutedOrAboveCapState() {
        var staleLayer = SonosProfileLayer()
        _ = staleLayer.plan([SonosPlaybackChange(setting: .volume, value: 20)], state: speaker(volume: 30))
        XCTAssertTrue(staleLayer.restorePlan(state: speaker(volume: 20), isFresh: false).isEmpty, "stale read must never raise volume")

        var mutedLayer = SonosProfileLayer()
        var mutedState = speaker(volume: 80)
        mutedState.isMuted = true
        _ = mutedLayer.plan([SonosPlaybackChange(setting: .volume, value: 20)], state: mutedState)
        XCTAssertTrue(mutedLayer.restorePlan(state: speaker(volume: 20), isFresh: true).isEmpty, "muted-at-80 -> unmuted-at-20 must never blast to 80")

        var highLayer = SonosProfileLayer()
        _ = highLayer.plan([SonosPlaybackChange(setting: .volume, value: 20)], state: speaker(volume: 65))
        XCTAssertTrue(highLayer.restorePlan(state: speaker(volume: 20), isFresh: true).isEmpty, "original > startVolumeCap must never blast speaker")
    }
}

@MainActor
final class SonosPlaybackSessionTests: XCTestCase {
    override func setUp() {
        SonosKnownPlayers.forget()
        SonosPlaybackActivity.resetForTesting()
        SonosVolumeEventHub.shared.resetForTesting()
    }

    override func tearDown() {
        SonosKnownPlayers.forget()
        SonosPlaybackActivity.resetForTesting()
        SonosVolumeEventHub.shared.resetForTesting()
    }
    private func session(_ fake: FakeSpeaker, showsVolume: Bool = true) -> SonosPlaybackSession {
        SonosPlaybackSession(
            player: livingRoom, controller: fake, nightChanges: nightProfile, nightEnds: "07:00",
            showsVolume: showsVolume, sleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
    }

    func testVolumeChangeShowsToastWithFormat() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.refresh(announce: true)
        XCTAssertNil(session.toast, "the first reading has nothing to compare with")
        await fake.setVolume(14)
        await session.refresh(announce: true)
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 14, isMuted: false, badges: [], nightLimit: nil, nightUntil: nil)
        )
    }

    func testAQuickVolumeReadShowsTheToastAndKeepsTheFormat() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.poll(announce: true)
        XCTAssertNil(session.toast, "the first poll reads the full state as the baseline")
        await fake.setVolume(11)
        await session.poll(announce: true)
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 11, isMuted: false, badges: [], nightLimit: nil, nightUntil: nil)
        )
    }

    func testPollSuppressesVolumeToastDuringQuietWindowAfterWrite() async {
        let fake = FakeSpeaker(speaker(volume: 30))
        let session = session(fake)
        await session.refresh(announce: false)
        await session.apply(kind: .movies, changes: [SonosPlaybackChange(setting: .volume, value: 20)])
        XCTAssertNil(session.toast)

        await fake.setVolume(19)
        await session.poll(announce: true)
        XCTAssertEqual(session.live?.volume, 19)
        XCTAssertNil(session.toast, "HTTP fallback poll must stay quiet during the post-write quiet window")
    }

    func testAPushedVolumeChangeShowsTheToastAtOnce() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.refresh(announce: true)
        session.receive(SonosVolumeEvent(volume: 12))
        XCTAssertNil(session.toast, "an event with the same level is not a change")
        session.receive(SonosVolumeEvent(volume: 16))
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 16, isMuted: false, badges: [], nightLimit: nil, nightUntil: nil)
        )
    }

    func testAReadAlreadyUnderWayDoesNotUndoAPushedChange() async throws {
        let fake = FakeSpeaker(speaker(volume: 12), delay: .milliseconds(100))
        let session = session(fake)
        await session.refresh(announce: true)
        let read = Task { await session.refresh(announce: true) }
        let deadline = ContinuousClock.now + .seconds(5)
        while await fake.reads < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        session.receive(SonosVolumeEvent(volume: 16))
        await read.value
        XCTAssertEqual(session.live?.volume, 16)
        guard case let .volume(_, level, _, _, _, _)? = session.toast else { return XCTFail("no toast") }
        XCTAssertEqual(level, 16, "the older level must not replace the pushed one")
    }

    func testTheToastNamesTheTitlesAudioNotTheSpeakersSignal() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        let stereo = TrackMenuBuilder.audioBadges(for: MediaTrack(id: 1, kind: .audio, displayTitle: "English", codec: "aac", channels: 2))
        XCTAssertEqual(stereo, [MediaBadge("AAC", style: .audio, detail: "2.0")])
        session.contentBadges = stereo
        await session.refresh(announce: true)
        session.receive(SonosVolumeEvent(volume: 13))
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 13, isMuted: false, badges: stereo,
                    nightLimit: nil, nightUntil: nil),
            "The speaker input must not override the stereo track")
        let surround = [MediaBadge("Dolby TrueHD", style: .dolby, detail: "7.1"), MediaBadge("Dolby Atmos", style: .dolby)]
        session.contentBadges = surround
        session.receive(SonosVolumeEvent(volume: 14))
        XCTAssertEqual(
            session.toast,
            .volume(room: "Living Room", level: 14, isMuted: false, badges: surround,
                    nightLimit: nil, nightUntil: nil))
    }

    func testPlaybackInfoAndVolumeAgreeWhenSwitchingDTSProfiles() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.refresh(announce: true)
        let cases = [
            ("dca", "DTS-HD MA", 8, "DTS-HD MA", "7.1"),
            ("dts", "MA", 6, "DTS-HD MA", "5.1"),
            ("dca", "DTS-HD HRA", 6, "DTS-HD", "5.1"),
            ("dts", "Main", 6, "DTS", "5.1")
        ]
        for (index, entry) in cases.enumerated() {
            let (codec, profile, channels, name, layout) = entry
            let track = MediaTrack(id: index, kind: .audio, displayTitle: "English", codec: codec,
                                   profile: profile, channels: channels)
            session.contentBadges = TrackMenuBuilder.audioBadges(for: track)
            session.receive(SonosVolumeEvent(volume: 13 + index))
            guard case let .volume(_, _, _, badges, _, _) = session.toast else { return XCTFail("no toast") }
            XCTAssertEqual(badges, [MediaBadge(name, style: .dts, detail: layout)])
            let info = PlaybackDiagnostics.base(
                from: .init(audio: .init(codec: codec, profile: profile, channels: channels)), mode: .plozzigen
            )
            XCTAssertEqual(info.audioCodecText, name)
            XCTAssertEqual(info.audioChannelsText, layout)
        }
    }

    func testOutsidePlaybackTheToastHasNoFormat() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.refresh(announce: true)
        session.receive(SonosVolumeEvent(volume: 13))
        guard case let .volume(_, _, _, badges, _, _)? = session.toast else { return XCTFail("no toast") }
        XCTAssertTrue(badges.isEmpty)
    }

    func testToastIsSilentWhenVolumeOnScreenIsOff() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake, showsVolume: false)
        await session.refresh(announce: true)
        await fake.setVolume(14)
        await session.refresh(announce: true)
        XCTAssertNil(session.toast)
    }

    func testNightOnWritesProfileAndOffRestoresIt() async {
        let fake = FakeSpeaker(speaker(volume: 30))
        let session = session(fake)
        await session.setNight(true)
        XCTAssertTrue(session.isNightOn)
        XCTAssertEqual(session.toast, .nightOn(until: "07:00", nightSound: true, subLevel: -4, volumeLimit: 20))
        var live = await fake.live
        XCTAssertEqual(live.volume, 20)
        XCTAssertEqual(live.nightMode, true)
        XCTAssertEqual(live.subLevel, -4)

        await session.setNight(false)
        XCTAssertFalse(session.isNightOn)
        live = await fake.live
        XCTAssertEqual(live.volume, 30)
        XCTAssertEqual(live.nightMode, false)
        XCTAssertEqual(live.subLevel, 0)
    }

    func testNightVolumeToastCarriesTheLimit() async {
        let fake = FakeSpeaker(speaker(volume: 30))
        let session = session(fake)
        await session.setNight(true)
        await fake.setVolume(18)
        await session.refresh(announce: true)
        guard case let .volume(_, level, _, _, limit, until)? = session.toast else {
            return XCTFail("expected a volume toast")
        }
        XCTAssertEqual(level, 18)
        XCTAssertEqual(limit, 20)
        XCTAssertEqual(until, "07:00")
    }

    func testFinishPutsTheSpeakerBack() async {
        let fake = FakeSpeaker(speaker(volume: 30))
        let session = session(fake)
        await session.apply(kind: .night, changes: nightProfile)
        await session.finish()
        let live = await fake.live
        XCTAssertEqual(live.volume, 30)
        XCTAssertFalse(session.isNightOn)
        XCTAssertNil(session.toast)
    }

    func testANightPressStillBeingWrittenWhenThePlayerClosesIsUndone() async throws {
        let fake = FakeSpeaker(speaker(volume: 30), delay: .milliseconds(30))
        let session = session(fake)
        let press = Task { await session.toggleNight() }
        let deadline = ContinuousClock.now + .seconds(5)
        while await fake.reads == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        await session.finish()
        await press.value
        let live = await fake.live
        XCTAssertEqual(live.volume, 30)
        XCTAssertEqual(live.nightMode, false)
        XCTAssertEqual(live.subLevel, 0)
        await session.toggleNight()
        XCTAssertFalse(session.isNightOn, "a closed session writes nothing more")
    }

    func testANightThatCouldNotBeUndoneIsUndoneWhenThePlayerCloses() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = session(fake)
        await session.setNight(true)
        await fake.setUnreachable(true)
        await session.setNight(false)
        await fake.setUnreachable(false)
        var live = await fake.live
        XCTAssertEqual(live.nightMode, true, "the speaker did not answer")
        await session.finish()
        live = await fake.live
        XCTAssertEqual(live.nightMode, false)
        XCTAssertEqual(live.subLevel, 0)
    }

    func testLeftoversTheSpeakerWasNotReadForSurviveTheNextProfile() async {
        let fake = FakeSpeaker(speaker(sub: -3))
        let session = session(fake)
        var saved: SonosSettingsSnapshot? = SonosSettingsSnapshot([.subLevel: 1])
        session.keepOriginals = { saved = $0 }
        await fake.setUnreachable(true)
        await session.recover(SonosSettingsSnapshot([.subLevel: 1]))
        await fake.setUnreachable(false)
        await session.apply(kind: .tvShows, changes: [SonosPlaybackChange(setting: .subLevel, value: -6)])
        XCTAssertEqual(saved?.values, [.subLevel: 1], "the room's own value, not the one an earlier run left")
        await session.finish()
        let live = await fake.live
        XCTAssertEqual(live.subLevel, 1)
        XCTAssertNil(saved)
    }

    func testALeftoverTheSpeakerDidNotReportIsStillWrittenBack() async {
        let fake = FakeSpeaker(SonosLiveState(volume: 12))
        let session = session(fake)
        await session.recover(SonosSettingsSnapshot([.nightMode: 0]))
        let writes = await fake.writes
        XCTAssertEqual(writes, [SonosPlaybackChange(setting: .nightMode, value: 0)])
    }

    func testSignedFormatting() {
        XCTAssertEqual(SonosVolumeToast.signed(3), "+3")
        XCTAssertEqual(SonosVolumeToast.signed(-4), "\u{2212}4")
        XCTAssertEqual(SonosVolumeToast.signed(0), "0")
    }

    func testFormatLabelWhenItChangesOnlyShowsOnFormatChange() async {
        let fake = FakeSpeaker(speaker(volume: 12))
        let session = SonosPlaybackSession(
            player: livingRoom, controller: fake, showsVolume: true, formatLabelMode: .whenItChanges,
            sleep: { _ in try await SonosTimer.sleep(for: .seconds(60)) }
        )
        let stereo = [MediaBadge("AAC", style: .audio, detail: "2.0")]
        let atmos = [MediaBadge("Dolby Atmos", style: .dolby)]
        session.contentBadges = stereo
        await session.refresh(announce: true)

        session.receive(SonosVolumeEvent(volume: 13))
        XCTAssertEqual(session.toast, .volume(room: "Living Room", level: 13, isMuted: false, badges: stereo, nightLimit: nil, nightUntil: nil))

        session.receive(SonosVolumeEvent(volume: 14))
        XCTAssertEqual(session.toast, .volume(room: "Living Room", level: 14, isMuted: false, badges: [], nightLimit: nil, nightUntil: nil))

        session.contentBadges = atmos
        session.receive(SonosVolumeEvent(volume: 15))
        XCTAssertEqual(session.toast, .volume(room: "Living Room", level: 15, isMuted: false, badges: atmos, nightLimit: nil, nightUntil: nil))
    }

    func testBaseAndNightLayerCollisionDoesNotBlastVolumeAfterManualAdjustment() async {
        let fake = FakeSpeaker(speaker(volume: 35))
        let session = session(fake)
        await session.apply(kind: .movies, changes: [SonosPlaybackChange(setting: .volume, value: 25)])
        session.nightChanges = [SonosPlaybackChange(setting: .volume, value: 15)]
        await session.setNight(true)
        var live = await fake.live
        XCTAssertEqual(live.volume, 15)

        // User manually raises volume from 15 to 25 (matching base's old written value).
        await fake.setVolume(25)
        await session.finish()
        live = await fake.live
        XCTAssertEqual(live.volume, 25, "base must not misinterpret manual adjustment to 25 and blast to 35")
    }
}

private struct FixedProfiles: SonosSoundProfilesStoring {
    let profiles: SonosSoundProfiles
    func load() -> SonosSoundProfiles { profiles }
    func save(_ profiles: SonosSoundProfiles) {}
}

private struct FixedDiscovery: SonosDiscovering {
    let players: [SonosPlayer]
    func discover(timeout: Duration) async throws -> [SonosPlayer] { players }
}

@MainActor
final class SonosVolumeMonitorTests: XCTestCase {
    override func setUp() {
        SonosKnownPlayers.forget()
        SonosPlaybackActivity.resetForTesting()
        SonosVolumeEventHub.shared.resetForTesting()
    }
    override func tearDown() {
        SonosKnownPlayers.forget()
        SonosPlaybackActivity.resetForTesting()
        SonosVolumeEventHub.shared.resetForTesting()
    }

    func testASpeakerThatIsFoundButCannotBeReadIsLookedForLessAndLessOften() async throws {
        let fake = FakeSpeaker(speaker())
        await fake.setUnreachable(true)
        let discovery = CountingDiscovery([livingRoom])
        var shown: SonosPlaybackSession?
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1")),
                discovery: discovery, controller: fake, interval: .milliseconds(1), retry: .milliseconds(10)
            ) { shown = $0 }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(shown)
        XCTAssertGreaterThan(discovery.searches, 0)
        XCTAssertLessThan(discovery.searches, 10, "waits double: 10, 20, 40, 80, 160, 320 ms")
    }

    func testASpeakerFoundBeforeIsReconnectedWithoutASearch() async throws {
        SonosKnownPlayers.remember([livingRoom])
        let discovery = CountingDiscovery([livingRoom])
        var shown: SonosPlaybackSession?
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1")),
                discovery: discovery, controller: FakeSpeaker(speaker()), interval: .milliseconds(20)
            ) { shown = $0 }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(shown?.player.id, "RINCON_1")
        XCTAssertEqual(discovery.searches, 0)
    }

    func testAnOpenTitleFollowsTheNightSchedule() async throws {
        let calendar = Calendar.current
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 21, minute: 59)))
        var now = start
        let fake = FakeSpeaker(speaker(volume: 30))
        let session = SonosPlaybackSession(player: livingRoom, controller: fake, nightChanges: nightProfile, showsVolume: false)
        await session.refresh(announce: false)
        let store = FixedProfiles(profiles: SonosSoundProfiles(
            selectedPlayerID: "RINCON_1", nightSchedule: SonosNightSchedule(isEnabled: true)
        ))
        let follow = Task { @MainActor in
            await SonosPlaybackStart.followNight(session, store: store, every: .milliseconds(10)) { now }
        }
        defer { follow.cancel() }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(session.isNightOn)
        now = start.addingTimeInterval(120)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(session.isNightOn)
        now = start.addingTimeInterval(10 * 3_600)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(session.isNightOn)
        let volume = await fake.live.volume
        XCTAssertEqual(volume, 30, "the speaker is back to its own level")
    }

    func testTheChosenRoomShowsItsVolumeAnywhereInTheApp() async throws {
        let fake = FakeSpeaker(speaker(volume: 12))
        var shown: SonosPlaybackSession?
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1")),
                discovery: FixedDiscovery(players: [livingRoom]), controller: fake,
                interval: .milliseconds(20)
            ) { shown = $0 }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(shown?.player.id, "RINCON_1")
        XCTAssertNil(shown?.toast, "no toast for the level the speaker already had")

        await fake.setVolume(15)
        try await Task.sleep(for: .milliseconds(150))
        if case let .volume(_, level, _, _, _, _)? = shown?.toast { XCTAssertEqual(level, 15) } else { XCTFail("no toast") }
    }

    func testAPlayerWithItsOwnSessionKeepsTheAppToastQuiet() async throws {
        let fake = FakeSpeaker(speaker(volume: 12))
        var shown: SonosPlaybackSession?
        SonosPlaybackActivity.runningSessions += 1
        defer { SonosPlaybackActivity.runningSessions -= 1 }
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1")),
                discovery: FixedDiscovery(players: [livingRoom]), controller: fake,
                interval: .milliseconds(20)
            ) { shown = $0 }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(150))
        await fake.setVolume(15)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNotNil(shown)
        XCTAssertNil(shown?.toast)
    }

    func testARoomThatStaysAwayIsLookedForLessAndLessOften() async throws {
        let discovery = CountingDiscovery([])
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1")),
                discovery: discovery, controller: FakeSpeaker(speaker()), retry: .milliseconds(10)
            ) { _ in }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertGreaterThan(discovery.searches, 0)
        XCTAssertLessThan(discovery.searches, 10, "waits double: 10, 20, 40, 80, 160, 320 ms")
    }

    func testNoRoomChosenShowsNothing() async throws {
        var shown: SonosPlaybackSession?
        let monitor = Task { @MainActor in
            await SonosVolumeMonitor.run(
                store: FixedProfiles(profiles: SonosSoundProfiles()),
                discovery: FixedDiscovery(players: [livingRoom]), controller: FakeSpeaker(speaker())
            ) { shown = $0 }
        }
        defer { monitor.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(shown)
    }
}

private final class CountingDiscovery: SonosDiscovering, @unchecked Sendable {
    let players: [SonosPlayer]
    private(set) var searches = 0
    init(_ players: [SonosPlayer]) { self.players = players }
    func discover(timeout: Duration) async throws -> [SonosPlayer] {
        searches += 1
        return players
    }
}

@MainActor
final class SonosPlaybackLaunchTests: XCTestCase {
    override func setUp() {
        SonosKnownPlayers.forget()
        SonosPlaybackActivity.resetForTesting()
        SonosVolumeEventHub.shared.resetForTesting()
    }
    override func tearDown() {
        SonosKnownPlayers.forget()
        SonosPlaybackActivity.resetForTesting()
        SonosVolumeEventHub.shared.resetForTesting()
    }

    private func store(_ changes: [SonosProfileKind: [SonosProfileChange]]) -> FixedProfiles {
        FixedProfiles(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1", changes: changes))
    }

    func testStartingAMovieWritesTheMoviesPreset() async throws {
        let fake = FakeSpeaker(speaker(volume: 30, sub: 0))
        let session = await SonosPlaybackStart.launch(
            kind: .movies,
            store: store([.movies: [SonosProfileChange(setting: .subLevel, value: -3)],
                          .tvShows: [SonosProfileChange(setting: .volumeLimit, value: 10)]]),
            discovery: CountingDiscovery([livingRoom]), controller: fake)
        XCTAssertNotNil(session)
        let writes = await fake.writes
        XCTAssertEqual(writes, [SonosPlaybackChange(setting: .subLevel, value: -3)], "only the movies preset, not TV shows'")
    }

    func testStartingAnEpisodeWritesTheTVShowsPreset() async throws {
        let fake = FakeSpeaker(speaker(volume: 30))
        _ = await SonosPlaybackStart.launch(
            kind: .tvShows,
            store: store([.movies: [SonosProfileChange(setting: .subLevel, value: -3)],
                          .tvShows: [SonosProfileChange(setting: .volumeLimit, value: 10)]]),
            discovery: CountingDiscovery([livingRoom]), controller: fake)
        let writes = await fake.writes
        XCTAssertEqual(writes, [SonosPlaybackChange(setting: .volume, value: 10)])
    }

    func testTheSpeakersOwnValuesAreSavedWhileAProfileIsOn() async throws {
        let fake = FakeSpeaker(speaker(sub: 1))
        let saved = MemoryProfiles(store([.movies: [SonosProfileChange(setting: .subLevel, value: -3)]]).profiles)
        let launched = await SonosPlaybackStart.launch(
            kind: .movies, store: saved, discovery: CountingDiscovery([livingRoom]), controller: fake)
        let session = try XCTUnwrap(launched)
        XCTAssertEqual(saved.load().before?.values, [.subLevel: 1])
        await fake.setUnreachable(true)
        await session.finish()
        XCTAssertEqual(saved.load().before?.values, [.subLevel: 1], "not back yet, so not forgotten")
    }

    func testATitleAfterTheAppWasClosedMidTitlePutsTheSpeakerBackFirst() async throws {
        let fake = FakeSpeaker(speaker(volume: 20, night: true, sub: -3))
        var profiles = store([.movies: [SonosProfileChange(setting: .subLevel, value: -3)]]).profiles
        profiles.before = SonosSettingsSnapshot([.subLevel: 1, .nightMode: 0, .volume: 35])
        let saved = MemoryProfiles(profiles)
        let launched = await SonosPlaybackStart.launch(
            kind: .movies, store: saved, discovery: CountingDiscovery([livingRoom]), controller: fake)
        let session = try XCTUnwrap(launched)
        XCTAssertEqual(saved.load().before?.values, [.subLevel: 1], "the room's own value, not the one left behind")
        await session.finish()
        let live = await fake.live
        XCTAssertEqual(live.subLevel, 1)
        XCTAssertEqual(live.nightMode, false)
        XCTAssertEqual(live.volume, 20, "never louder on its own")
        XCTAssertNil(saved.load().before)
    }

    func testATitleStartedWhileTheLastOneIsStillPuttingTheSpeakerBackWaitsForIt() async throws {
        let fake = FakeSpeaker(speaker(sub: 0), delay: .milliseconds(20))
        let saved = MemoryProfiles(store([
            .movies: [SonosProfileChange(setting: .subLevel, value: -3)],
            .tvShows: [SonosProfileChange(setting: .subLevel, value: -6)]
        ]).profiles)
        let discovery = CountingDiscovery([livingRoom])
        let movie = await SonosPlaybackStart.launch(kind: .movies, store: saved, discovery: discovery, controller: fake)
        SonosPlaybackActivity.finish(try XCTUnwrap(movie))
        let episode = await SonosPlaybackStart.launch(kind: .tvShows, store: saved, discovery: discovery, controller: fake)
        await SonosPlaybackActivity.finish(try XCTUnwrap(episode)).value
        let live = await fake.live
        XCTAssertEqual(live.subLevel, 0)
        XCTAssertNil(saved.load().before)
    }

    func testAKnownSpeakerIsNotSearchedForAgain() async throws {
        let discovery = CountingDiscovery([livingRoom])
        let fake = FakeSpeaker(speaker())
        let presets = store([.movies: [SonosProfileChange(setting: .subLevel, value: -3)]])
        _ = await SonosPlaybackStart.launch(kind: .movies, store: presets, discovery: discovery, controller: fake)
        _ = await SonosPlaybackStart.launch(kind: .movies, store: presets, discovery: discovery, controller: fake)
        XCTAssertEqual(discovery.searches, 1, "the second title reuses the speaker found for the first")
    }

    func testCancelledLaunchBeforeRecoverWritesNothing() async throws {
        let fake = FakeSpeaker(speaker(volume: 20, sub: 0))
        var profiles = SonosSoundProfiles(
            selectedPlayerID: "RINCON_1",
            changes: [.movies: [SonosProfileChange(setting: .nightMode, value: 1)]]
        )
        profiles.before = SonosSettingsSnapshot([.subLevel: 4])
        let saved = MemoryProfiles(profiles)
        let cancellingDiscovery = CancellingDiscovery(players: [livingRoom])
        let task = Task { @MainActor in
            await SonosPlaybackStart.launch(
                kind: .movies, store: saved, discovery: cancellingDiscovery, controller: fake
            )
        }
        cancellingDiscovery.onDiscover = { task.cancel() }
        let session = await task.value
        XCTAssertNil(session)
        let writes = await fake.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testCancelledLaunchBetweenTitleAndNightRestoresSpeaker() async throws {
        let activeNight = SonosNightSchedule(isEnabled: true, startMinutes: 0, endMinutes: 23 * 60 + 59)
        let profiles = SonosSoundProfiles(
            selectedPlayerID: "RINCON_1",
            changes: [
                .movies: [SonosProfileChange(setting: .subLevel, value: -3)],
                .night: [SonosProfileChange(setting: .nightMode, value: 1)]
            ],
            nightSchedule: activeNight
        )
        let saved = MemoryProfiles(profiles)
        let fake = HookedSpeaker(speaker(volume: 20, night: false, sub: 0))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 12)))
        let task = Task { @MainActor in
            await SonosPlaybackStart.launch(
                kind: .movies, store: saved, discovery: CountingDiscovery([livingRoom]),
                controller: fake, now: noon
            )
        }
        await fake.setOnWrite { setting in
            if setting == .subLevel { task.cancel() }
        }
        let session = await task.value
        XCTAssertNil(session)
        let live = await fake.live
        XCTAssertEqual(live.subLevel, 0, "partial write from title profile must be restored")
        XCTAssertEqual(live.nightMode, false, "cancelled launch must not apply night profile")
        XCTAssertNil(saved.load().before)
    }

    func testLaunchPerformsSingleStateReadAndNetWritesAcrossRecoverTitleAndNight() async throws {
        let activeNight = SonosNightSchedule(isEnabled: true, startMinutes: 0, endMinutes: 23 * 60 + 59)
        var profiles = SonosSoundProfiles(
            selectedPlayerID: "RINCON_1",
            changes: [
                .movies: [SonosProfileChange(setting: .volume, value: 25), SonosProfileChange(setting: .subLevel, value: -3)],
                .night: [SonosProfileChange(setting: .volume, value: 15), SonosProfileChange(setting: .nightMode, value: 1)]
            ],
            nightSchedule: activeNight
        )
        profiles.before = SonosSettingsSnapshot([.subLevel: 1])
        let saved = MemoryProfiles(profiles)
        let fake = HookedSpeaker(speaker(volume: 35, night: false, sub: -3))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 12)))

        let session = await SonosPlaybackStart.launch(
            kind: .movies, store: saved, discovery: CountingDiscovery([livingRoom]),
            controller: fake, now: noon
        )
        XCTAssertNotNil(session)
        let stateReads = await fake.stateReads
        let live = await fake.live
        XCTAssertEqual(stateReads, 1, "launch should read full speaker state once")
        XCTAssertEqual(live.volume, 15)
        XCTAssertEqual(live.nightMode, true)
        XCTAssertEqual(live.subLevel, -3)
        XCTAssertEqual(saved.load().before?.values[.subLevel], 1)
    }

    func testKidsProfileNeverLaunchesSonosOrMutatesSpeaker() async {
        let fake = FakeSpeaker(speaker(volume: 35))
        let discovery = CountingDiscovery([livingRoom])
        let session = await SonosPlaybackStart.launch(
            kind: .movies, isKids: true,
            store: store([.movies: [SonosProfileChange(setting: .volume, value: 15)]]),
            discovery: discovery, controller: fake
        )
        XCTAssertNil(session)
        XCTAssertEqual(discovery.searches, 0)
        let writes = await fake.writes
        XCTAssertTrue(writes.isEmpty)
    }
}

private final class CancellingDiscovery: SonosDiscovering, @unchecked Sendable {
    let players: [SonosPlayer]
    var onDiscover: (@Sendable () -> Void)?
    init(players: [SonosPlayer]) { self.players = players }
    func discover(timeout: Duration) async throws -> [SonosPlayer] {
        onDiscover?()
        return players
    }
}

private actor HookedSpeaker: SonosControlling {
    var live: SonosLiveState
    private(set) var stateReads = 0
    private(set) var volumeReads = 0
    private var isUnreachable = false
    private var onWrite: (@Sendable (SonosSetting) -> Void)?

    init(_ live: SonosLiveState) { self.live = live }
    func setOnWrite(_ handler: @escaping @Sendable (SonosSetting) -> Void) { onWrite = handler }
    func setUnreachable(_ value: Bool) { isUnreachable = value }

    func state(of player: SonosPlayer) async throws -> SonosLiveState {
        stateReads += 1
        if isUnreachable { throw URLError(.timedOut) }
        return live
    }

    func volume(of player: SonosPlayer) async throws -> SonosVolumeReading {
        volumeReads += 1
        if isUnreachable { throw URLError(.timedOut) }
        return SonosVolumeReading(volume: live.volume, isMuted: live.isMuted)
    }

    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {
        if isUnreachable { throw URLError(.timedOut) }
        switch setting {
        case .volume: live.volume = value
        case .nightMode: live.nightMode = value == 1
        case .subLevel: live.subLevel = value
        default: break
        }
        onWrite?(setting)
    }
}

@MainActor
final class SonosResilienceTests: XCTestCase {
    func testSingleTransientReadFailureDoesNotMarkHealthySessionUnreachable() async {
        let fake = HookedSpeaker(speaker(volume: 12))
        let session = SonosPlaybackSession(player: livingRoom, controller: fake)
        await session.refresh(announce: false)
        XCTAssertTrue(session.isReachable)

        await fake.setUnreachable(true)
        await session.poll(announce: false)
        XCTAssertTrue(session.isReachable, "a single transient read failure must not tear down a healthy session")

        await fake.setUnreachable(false)
        await session.poll(announce: false)
        XCTAssertTrue(session.isReachable)
        XCTAssertEqual(session.consecutiveReadFailures, 0)

        await fake.setUnreachable(true)
        await session.poll(announce: false)
        XCTAssertTrue(session.isReachable)
        await session.poll(announce: false)
        XCTAssertFalse(session.isReachable, "two consecutive read failures mark the session unreachable")
    }

    func testSingleTransientReadFailureWithHealthyEventsKeepsSessionReachable() async {
        let fake = HookedSpeaker(speaker(volume: 12))
        let session = SonosPlaybackSession(player: livingRoom, controller: fake)
        session.isAppWide = true
        await session.refresh(announce: false)
        session.hasEvents = true

        await fake.setUnreachable(true)
        await session.poll(announce: false)
        XCTAssertTrue(session.isReachable)
        await session.poll(announce: false)
        XCTAssertFalse(session.isReachable)
    }

    func testDroppedHealthyWebSocketFallsBackToPollingWithoutMarkingUnreachable() async {
        let fake = HookedSpeaker(speaker(volume: 12))
        let session = SonosPlaybackSession(player: livingRoom, controller: fake)
        await session.refresh(announce: false)

        session.hasEvents = true
        session.handleEventsDropped()
        XCTAssertFalse(session.hasEvents)
        XCTAssertTrue(session.isReachable, "drop must not tear down session; HTTP polling determines reachability")
    }

    #if os(tvOS)
    func testAudioRowsAndPreferredFocusRespectSonos() async {
        let audio = SystemPlaybackAudio(backend: SystemPlaybackAudioPreferences(readState: {
            .init(values: [.reduceLoudSounds: true])
        }))
        await audio.refresh().value
        let model = PlayerControlsModel(systemAudio: audio)
        let rowsWithoutSonos = PlayerOptionsPanel.audioRows(model: model, actions: .init(), hasSonos: false)
        XCTAssertEqual(rowsWithoutSonos.count, 1)

        let rowsWithSonos = PlayerOptionsPanel.audioRows(model: model, actions: .init(), hasSonos: true)
        XCTAssertTrue(rowsWithSonos.isEmpty)
        XCTAssertEqual(
            PlayerOptionsPanel.preferredFocus(
                for: .audio, subtitleScreen: .tracks, model: model, hasSonos: true
            ),
            .row(AudioPaneView.sonosSlot)
        )
    }
    #endif

    func testAppWideMonitorWithHealthyEventsUsesLightweightVolumePoll() async {
        let fake = HookedSpeaker(speaker(volume: 12))
        let session = SonosPlaybackSession(player: livingRoom, controller: fake)
        session.isAppWide = true
        await session.refresh(announce: false)
        session.hasEvents = true

        for _ in 0..<5 {
            await session.poll(announce: false)
        }
        let stateReads = await fake.stateReads
        let volumeReads = await fake.volumeReads
        XCTAssertEqual(stateReads, 1, "only the initial baseline read should send full SOAP state requests")
        XCTAssertEqual(volumeReads, 5, "healthy app-wide polling should use lightweight volume reads")
    }

    #if canImport(SwiftUI) && canImport(UIKit)
    func testCancelledHoldAfterLaunchDoesNotAttachOrPollAndFinishesSession() async {
        let fake = HookedSpeaker(speaker(volume: 20))
        let session = SonosPlaybackSession(player: livingRoom, controller: fake)
        let holder = SonosPlaybackHolder()
        var followCalled = false
        var finishCalled = false
        let runningBefore = SonosPlaybackActivity.runningSessions

        var task: Task<Void, Never>?
        task = Task { @MainActor in
            await holdSonosPlayback(
                .movies,
                holder: holder,
                launch: { _ in
                    task?.cancel()
                    return session
                },
                follow: { _ in followCalled = true },
                finish: { _ in finishCalled = true }
            )
        }
        await task?.value

        XCTAssertNil(holder.session)
        XCTAssertEqual(SonosPlaybackActivity.runningSessions, runningBefore)
        XCTAssertFalse(followCalled)
        XCTAssertTrue(finishCalled)
        let stateReads = await fake.stateReads
        let volumeReads = await fake.volumeReads
        XCTAssertEqual(stateReads, 0)
        XCTAssertEqual(volumeReads, 0)
    }
    #endif
}
