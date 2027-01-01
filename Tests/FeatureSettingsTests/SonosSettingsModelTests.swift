#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import Foundation
import Testing
@testable import FeatureSettings

private final class MemoryProfilesStore: SonosSoundProfilesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var profiles: SonosSoundProfiles
    init(_ profiles: SonosSoundProfiles = .default) { self.profiles = profiles }
    func load() -> SonosSoundProfiles { lock.withLock { profiles } }
    func save(_ profiles: SonosSoundProfiles) { lock.withLock { self.profiles = profiles } }
}

private struct FakeDiscovery: SonosDiscovering {
    var players: [SonosPlayer] = []
    var fails = false
    func discover(timeout: Duration) async throws -> [SonosPlayer] {
        if fails { throw SonosError.badResponse }
        return players
    }
}

/// Finds nothing the first time, as with a speaker that is still starting up.
private actor LateDiscovery: SonosDiscovering {
    private var searches = 0
    func discover(timeout: Duration) async throws -> [SonosPlayer] {
        searches += 1
        return searches == 1 ? [] : [livingRoom]
    }
}

private final class FakeControl: SonosControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var current: SonosLiveState
    private var writes: [SonosSetting: Int] = [:]
    private var shouldFail = false
    private(set) var stateReads = 0
    private(set) var volumeReads = 0
    private(set) var formatReads = 0
    init(_ state: SonosLiveState) { current = state }
    var written: [SonosSetting: Int] { lock.withLock { writes } }
    func setFailing(_ failing: Bool) { lock.withLock { shouldFail = failing } }
    func state(of player: SonosPlayer) async throws -> SonosLiveState {
        try lock.withLock {
            stateReads += 1
            if shouldFail { throw SonosError.badResponse }
            return current
        }
    }
    func volume(of player: SonosPlayer) async throws -> SonosVolumeReading {
        try lock.withLock {
            volumeReads += 1
            if shouldFail { throw SonosError.badResponse }
            return SonosVolumeReading(volume: current.volume, isMuted: current.isMuted)
        }
    }
    func format(of player: SonosPlayer) async -> String? {
        lock.withLock {
            formatReads += 1
            return shouldFail ? nil : current.format
        }
    }
    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {
        lock.withLock { writes[setting] = value }
    }
}

private let livingRoom = SonosPlayer(
    id: "RINCON_1", roomName: "Living Room", modelName: "Arc Ultra", host: "10.0.0.2:1400",
    isHomeTheater: true, groupMembers: ["Arc Ultra", "Era 300", "Era 300", "Sub 4"])
private let kitchen = SonosPlayer(
    id: "RINCON_2", roomName: "Kitchen", modelName: "Play:5", host: "10.0.0.3:1400",
    isHomeTheater: false, groupMembers: ["Play:5"])

@MainActor
private func makeModel(
    players: [SonosPlayer] = [kitchen, livingRoom], fails: Bool = false,
    profiles: SonosSoundProfiles = .default, state: SonosLiveState = SonosLiveState(volume: 12, subLevel: 2, speechLevel: 2)
) -> (SonosSettingsModel, MemoryProfilesStore, FakeControl) {
    let store = MemoryProfilesStore(profiles)
    let control = FakeControl(state)
    let defaults = UserDefaults(suiteName: "SonosSettingsModelTests.\(UUID().uuidString)")!
    let model = SonosSettingsModel(
        discovery: FakeDiscovery(players: players, fails: fails), control: control, store: store,
        disabledStore: SonosDisabledProfiles(defaults: defaults))
    return (model, store, control)
}

@MainActor
@Suite("Sonos settings model")
struct SonosSettingsModelTests {
    @Test func startsOnStartAndLooksOnlyWhenAsked() {
        let (model, _, _) = makeModel()
        #expect(model.step == .start)
        #expect(!model.hasRoom)
    }

    @Test func foundListsTheTVRoomFirst() async {
        let (model, _, _) = makeModel()
        await model.runSearch()
        #expect(model.step == .found)
        #expect(model.rooms.map(\.id) == ["RINCON_1", "RINCON_2"])
    }

    @Test func nothingFoundWhenNoRoomsOrDiscoveryFails() async {
        let (empty, _, _) = makeModel(players: [])
        await empty.runSearch()
        #expect(empty.step == .nothingFound)
        let (failing, _, _) = makeModel(fails: true)
        await failing.runSearch()
        #expect(failing.step == .nothingFound)
    }

    @Test func choosingARoomSavesItAndConnects() async {
        let (model, store, _) = makeModel()
        await model.runSearch()
        model.choose(livingRoom)
        #expect(model.step == .connected)
        #expect(store.load().selectedPlayerID == "RINCON_1")
        #expect(store.load().selectedRoomName == "Living Room")
        #expect(model.hasRoom)
    }

    @Test func stoppingReturnsToStart() {
        let (model, _, _) = makeModel()
        model.find()
        #expect(model.step == .looking)
        model.stopSearching()
        #expect(model.step == .start)
    }

    @Test func addedSettingStartsWhereTheSpeakerIs() async {
        let (model, store, _) = makeModel()
        await model.runSearch()
        model.choose(livingRoom)
        await model.refreshLive()
        model.add(.speechEnhancement, to: .movies)
        model.add(.volume, to: .movies)
        #expect(model.value(of: .speechEnhancement, in: .movies) == 2)
        #expect(model.value(of: .volume, in: .movies) == 12)
        #expect(store.load().changes(for: .movies).count == 2)
        #expect(!model.addable(in: .movies).contains(.volume))
    }

    @Test func unifiedVolumeSettingCoversFullZeroToHundredRange() {
        let (model, _, _) = makeModel()
        model.add(.volume, to: .movies)
        model.set(.volume, to: 90, in: .movies)
        #expect(model.value(of: .volume, in: .movies) == 90)
        #expect(!model.addable(in: .movies).contains(.volumeLimit))
    }

    @Test func removeAndClear() {
        let (model, store, _) = makeModel()
        model.add(.speechEnhancement, to: .tvShows)
        model.add(.subLevel, to: .tvShows)
        model.remove(.speechEnhancement, from: .tvShows)
        #expect(model.changes(in: .tvShows).compactMap(\.setting) == [.subLevel])
        model.clear(.tvShows)
        #expect(store.load().changes(for: .tvShows).isEmpty)
    }

    @Test func rowsListInTheMockOrder() {
        let (model, _, _) = makeModel()
        model.add(.volume, to: .movies)
        model.add(.subLevel, to: .movies)
        model.add(.speechEnhancement, to: .movies)
        #expect(model.changes(in: .movies).compactMap(\.setting) == [.speechEnhancement, .subLevel, .volume])
    }

    @Test func switchingAProfileOffLeavesTheSpeakerAloneAndKeepsTheRows() {
        let (model, store, _) = makeModel()
        model.add(.speechEnhancement, to: .movies)
        model.setOn(false, for: .movies)
        #expect(!model.isOn(.movies))
        #expect(store.load().changes(for: .movies).isEmpty)
        #expect(model.value(of: .speechEnhancement, in: .movies) != nil)
        model.setOn(true, for: .movies)
        #expect(model.isOn(.movies))
        #expect(store.load().changes(for: .movies).count == 1)
    }

    @Test func nightSwitchIsTheSchedule() {
        let (model, store, _) = makeModel()
        #expect(!model.isOn(.night))
        model.setOn(true, for: .night)
        #expect(store.load().nightSchedule.isEnabled)
    }

    @Test func nightHoursNeverMeet() {
        let (model, store, _) = makeModel()
        #expect(model.nightStartHour == 22 && model.nightEndHour == 7)
        model.setNightStartHour(7)
        #expect(model.nightStartHour != model.nightEndHour)
        model.setNightEndHour(23)
        #expect(store.load().nightSchedule.endMinutes != store.load().nightSchedule.startMinutes)
    }

    @Test func roomsWithoutSubsDoNotOfferSubOrSurrounds() async {
        let (model, _, _) = makeModel()
        await model.runSearch()
        model.choose(kitchen)
        #expect(!model.isOffered(.subLevel))
        #expect(!model.isOffered(.surroundLevel))
        model.choose(livingRoom)
        #expect(model.isOffered(.subLevel))
        #expect(model.isOffered(.surroundLevel))
    }

    @Test func restoreNowPutsTheSnapshotBackAndForgetsItWithoutTouchingVolume() async {
        var profiles = SonosSoundProfiles(selectedPlayerID: "RINCON_1", selectedRoomName: "Living Room")
        profiles.before = SonosSettingsSnapshot([.volume: 20, .subLevel: 7])
        let (model, store, control) = makeModel(profiles: profiles)
        await model.runSearch()
        await model.restoreNow()
        #expect(control.written == [.subLevel: 7], "Volume must never be restored from a stale snapshot")
        #expect(control.written[.volume] == nil)
        #expect(store.load().before == nil)
        #expect(!model.restoreFailed)
    }

    @Test func restoreNowClearsVolumeOnlySnapshotWithoutWriting() async {
        var profiles = SonosSoundProfiles(selectedPlayerID: "RINCON_1", selectedRoomName: "Living Room")
        profiles.before = SonosSettingsSnapshot([.volume: 20])
        let (model, store, control) = makeModel(profiles: profiles)
        await model.runSearch()
        await model.restoreNow()
        #expect(control.written.isEmpty)
        #expect(store.load().before == nil)
        #expect(!model.restoreFailed)
    }

    /// A home with one room chosen, a profile set up, and something Plozz left changed on the speaker.
    private func chosenRoom() -> SonosSoundProfiles {
        var profiles = SonosSoundProfiles.default
        profiles.selectedPlayerID = livingRoom.id
        profiles.selectedRoomName = livingRoom.roomName
        profiles.changes[.movies] = [SonosProfileChange(setting: .subLevel, value: 5)]
        profiles.before = SonosSettingsSnapshot([.volume: 40, .subLevel: 7])
        return profiles
    }

    @Test func removingTheRoomForgetsItPutsItsSoundBackAndKeepsTheProfiles() async {
        let (model, store, control) = makeModel(profiles: chosenRoom())
        await model.runSearch()
        await model.removeRoom()?.value
        #expect(!model.hasRoom)
        #expect(model.step == .start)
        #expect(store.load().selectedPlayerID == nil)
        #expect(store.load().selectedRoomName == nil)
        #expect(store.load().before == nil)
        #expect(store.load().changes(for: .movies).count == 1)
        #expect(control.written == [.subLevel: 7], "The volume is never put back up")
    }

    @Test func aRoomThatIsGoneCanStillBeRemoved() async {
        let (model, store, control) = makeModel(players: [], profiles: chosenRoom())
        await model.runSearch()
        #expect(model.removeRoom() == nil)
        #expect(store.load().selectedPlayerID == nil)
        #expect(control.written.isEmpty)
    }

    @Test func choosingAnotherRoomPutsTheFirstOnesSoundBack() async {
        let (model, store, control) = makeModel(profiles: chosenRoom())
        await model.runSearch()
        #expect(model.choose(livingRoom) == nil, "The same room gives nothing up")
        #expect(store.load().before != nil)
        await model.choose(kitchen)?.value
        #expect(store.load().selectedPlayerID == kitchen.id)
        #expect(store.load().before == nil)
        #expect(control.written == [.subLevel: 7])
        #expect(model.hasSoundProfiles)
    }

    @Test func lookingAgainKeepsTheChosenRoom() {
        let (model, store, _) = makeModel(profiles: chosenRoom())
        model.find()
        model.stopSearching()
        #expect(model.hasRoom)
        #expect(store.load().selectedPlayerID == livingRoom.id)
    }

    @Test func restoreNowSaysWhenTheSpeakerIsNotThere() async {
        var profiles = SonosSoundProfiles(selectedPlayerID: "RINCON_1")
        profiles.before = SonosSettingsSnapshot([.volume: 20, .subLevel: 7])
        let (model, store, _) = makeModel(players: [], profiles: profiles)
        await model.restoreNow()
        #expect(model.restoreFailed)
        #expect(store.load().before != nil)
    }

    @Test func aRoomThatIsMissingAtFirstIsLookedForAgain() async throws {
        let model = SonosSettingsModel(
            discovery: LateDiscovery(), control: FakeControl(SonosLiveState(volume: 12)),
            store: MemoryProfilesStore(SonosSoundProfiles(selectedPlayerID: "RINCON_1")),
            disabledStore: SonosDisabledProfiles(
                defaults: UserDefaults(suiteName: "SonosSettingsModelTests.\(UUID().uuidString)")!))
        let polling = Task { await model.pollLive(interval: .milliseconds(5), retry: .milliseconds(5)) }
        defer { polling.cancel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while model.liveState == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.room?.id == "RINCON_1")
        #expect(model.liveState?.volume == 12)
    }

    @Test func theSnapshotFollowsPlaybackAndTheRoom() {
        let (model, store, _) = makeModel(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1"))
        var saved = store.load()
        saved.before = SonosSettingsSnapshot([.bass: 2])
        store.save(saved)
        model.showsVolumeOnScreen = false
        #expect(store.load().before?[.bass] == 2)
        model.choose(livingRoom)
        #expect(store.load().before?[.bass] == 2)
        model.choose(kitchen)
        #expect(store.load().before == nil)
    }

    @Test func liveReadoutComesFromTheSpeaker() async {
        let (model, _, _) = makeModel(profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1"))
        await model.runSearch()
        await model.refreshLive()
        #expect(model.liveValue(for: .volume) == 12)
        #expect(model.liveValue(for: .speechEnhancement) == 2)
    }

    @Test func nowTabUsesLightweightVolumeAndFormatReadsAndInvalidatesAfterFailures() async {
        let (model, _, control) = makeModel(
            profiles: SonosSoundProfiles(selectedPlayerID: "RINCON_1"),
            state: SonosLiveState(volume: 18, format: "Dolby Atmos")
        )
        model.tab = .now
        await model.runSearch()
        await model.refreshNowLive()
        #expect(control.stateReads == 0)
        #expect(control.volumeReads == 1)
        #expect(control.formatReads == 1)
        #expect(model.liveState?.volume == 18)
        #expect(model.liveState?.format == "Dolby Atmos")

        control.setFailing(true)
        for _ in 0..<SonosSettingsModel.rediscoveryFailureThreshold {
            await model.refreshNowLive()
        }
        #expect(model.room == nil, "consecutive failures invalidate stale DHCP room entry")
    }

    @Test func settingInfoFormatsValues() {
        let sub = SonosSettingInfo.info(for: .subLevel)
        #expect(sub.numberText(3) == "+3")
        #expect(sub.numberText(-4) == "−4")
        #expect(sub.numberText(0) == "0")
        #expect(SonosSettingInfo.info(for: .nightMode).numberText(1) == nil)
        #expect(SonosSettingInfo.info(for: .volume).options.last == 100)
    }
}
#endif
