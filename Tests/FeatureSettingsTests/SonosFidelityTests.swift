#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import Foundation
import Testing
@testable import FeatureSettings

private final class MemoryStore: SonosSoundProfilesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var profiles = SonosSoundProfiles.default
    func load() -> SonosSoundProfiles { lock.withLock { profiles } }
    func save(_ profiles: SonosSoundProfiles) { lock.withLock { self.profiles = profiles } }
}

private struct FixedDiscovery: SonosDiscovering {
    var players: [SonosPlayer] = []
    func discover(timeout: Duration) async throws -> [SonosPlayer] { players }
}

private let arcRoom = SonosPlayer(
    id: "R", roomName: "Living Room", modelName: "Arc Ultra", host: "10.0.0.2:1400", isHomeTheater: true)

private struct FixedControl: SonosControlling {
    var state: SonosLiveState
    func state(of player: SonosPlayer) async throws -> SonosLiveState { state }
    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {}
}

@MainActor
private func makeModel(state: SonosLiveState = SonosLiveState(volume: 12)) -> SonosSettingsModel {
    let defaults = UserDefaults(suiteName: "SonosFidelityTests.\(UUID().uuidString)")!
    return SonosSettingsModel(
        discovery: FixedDiscovery(players: [arcRoom]), control: FixedControl(state: state), store: MemoryStore(),
        disabledStore: SonosDisabledProfiles(defaults: defaults))
}

@Suite("Sonos table layout")
struct SonosTableLayoutTests {
    @Test func aProfileIsOneColumnWhileItFits() {
        let layout = SonosTableLayout.make(isNight: false, settings: [.speechEnhancement, .subLevel], canAdd: true)
        #expect(layout.sections.count == 1)
        #expect(layout.sections[0].columns == [[.setting(.speechEnhancement), .setting(.subLevel), .add]])
        #expect(!layout.isTwoColumn)
    }

    @Test func aProfileSplitsInTwoPastSevenRows() {
        let all: [SonosSetting] = SonosSettingInfo.order
        let layout = SonosTableLayout.make(isNight: false, settings: all, canAdd: false)
        #expect(layout.isTwoColumn)
        #expect(layout.sections[0].columns.map(\.count) == [7, 6])
        let eight = SonosTableLayout.make(isNight: false, settings: Array(all.prefix(7)), canAdd: true)
        #expect(eight.sections[0].columns.map(\.count) == [4, 4])
    }

    @Test func nightKeepsItsScheduleApartFromItsSettings() {
        let narrow = SonosTableLayout.make(isNight: true, settings: [.nightMode, .subLevel, .volumeLimit], canAdd: true)
        #expect(narrow.sections.map(\.label) == [.schedule, .settings])
        #expect(narrow.sections[0].columns == [[.start, .end]])
        #expect(narrow.sections[1].columns.count == 1)
        let wide = SonosTableLayout.make(isNight: true, settings: SonosSettingInfo.order, canAdd: false)
        #expect(wide.sections[0].columns == [[.start], [.end]])
        #expect(wide.sections[1].columns.count == 2)
        #expect(wide.isTwoColumn)
    }

    @Test func anEmptyProfileWithNothingToAddHasNoRows() {
        #expect(SonosTableLayout.make(isNight: false, settings: [], canAdd: false).rows.isEmpty)
    }

    @Test func theAddListSplitsTheSpeakerFromTheRest() {
        let columns = SonosAddColumns.make(offered: SonosSettingInfo.order)
        #expect(columns.left == [.speechEnhancement, .nightMode, .heightLevel, .tvDialogSync, .bass, .treble, .loudness, .trueplay])
        #expect(columns.right.map(\.group) == [.sub, .surrounds, .volume])
        #expect(columns.right[1].settings == [.surroundLevel, .musicSurroundLevel, .musicSurroundMode])
        #expect(SonosAddColumns.make(offered: []).isEmpty)
    }
}

@Suite("Sonos groove")
struct SonosGrooveTests {
    private func levels(_ setting: SonosSetting, _ value: Int, reach: Int? = nil) -> SonosGrooveGeometry {
        SonosGrooveGeometry(
            scale: .levels(range: setting.range, signed: setting.isSigned, reach: reach ?? setting.range.upperBound),
            value: value, length: 480, padding: 21)
    }

    @Test func aFewLevelsAreCutIntoOnePiecePerLevel() {
        let speech = levels(.speechEnhancement, 3)
        #expect(speech.pieces.count == 4)
        #expect(speech.pieces.first?.isFirst == true && speech.pieces.last?.isLast == true)
        // filled up to level 3 of 4: the last piece is empty
        #expect(speech.pieces.last?.fills.isEmpty == true)
        #expect(speech.pieces[2].fills.count == 1)
    }

    @Test func aSignedGrooveFillsFromNeutralAndHasAGapThere() {
        let positive = levels(.subLevel, 4)
        let negative = levels(.subLevel, -4)
        #expect(positive.pieces.count == 2)
        #expect(positive.spans.count == 1 && negative.spans.count == 1)
        #expect(positive.spans[0].lowerBound == negative.spans[0].upperBound)
        #expect(positive.thumb > negative.thumb)
    }

    @Test func startVolumeHasAFainterStretchPastItsCap() {
        let start = levels(.volume, 25, reach: SonosProfileApplier.startVolumeCap)
        #expect(start.pieces.count == 2)
        #expect(start.pieces.last?.isBeyondStop == true)
        #expect(levels(.volumeLimit, 25).pieces.count == 1)
    }

    @Test func everyGrooveIsTheSameLength() {
        #expect(levels(.subLevel, 0).width == levels(.speechEnhancement, 0).width)
        #expect(levels(.subLevel, 0).g1 - levels(.subLevel, 0).g0 == CGFloat(480 + 26))
    }

    @Test func hoursWrapPastMidnightOnALineFromNoonToNoon() {
        let night = SonosGrooveGeometry(scale: .hours(from: 22, to: 7), value: 7, length: 480, padding: 21)
        #expect(night.spans.count == 1)
        let evening = SonosGrooveGeometry(scale: .hours(from: 20, to: 23), value: 20, length: 480, padding: 21)
        #expect(evening.spans.count == 1)
        // midnight sits in the middle of the line
        let midnight = SonosGrooveGeometry(scale: .hours(from: 22, to: 7), value: 0, length: 480, padding: 21)
        #expect(midnight.thumb == CGFloat(21 + 240))
        let acrossNoon = SonosGrooveGeometry(scale: .hours(from: 11, to: 13), value: 11, length: 480, padding: 21)
        #expect(acrossNoon.spans.count == 2)
    }

    @Test func aTapPicksAValueWithinReach() {
        let start = levels(.volume, 10, reach: 40)
        #expect(start.value(atX: start.x2) == 40)
        #expect(start.value(atX: start.x1) == 0)
        let sub = levels(.subLevel, 0)
        #expect(sub.value(atX: (sub.x1 + sub.x2) / 2) == 0)
    }
}

@MainActor
@Suite("Sonos settings the mock adds")
struct SonosMockSettingsTests {
    @Test func unifiedVolumeSettingIsSingleRowInEveryProfile() {
        let model = makeModel()
        for tab in [SonosTab.movies, .night] {
            #expect(model.addable(in: tab).contains(.volume))
            #expect(!model.addable(in: tab).contains(.volumeLimit))
        }
        model.add(.volume, to: .movies)
        #expect(model.value(of: .volume, in: .movies) == SonosModelDefaults.limit)
        #expect(model.changes(in: .movies).compactMap(\.setting) == [.volume])
    }

    @Test func rowsListInTheMockOrder() {
        let model = makeModel()
        for setting in SonosSettingInfo.order.reversed() { model.add(setting, to: .tvShows) }
        #expect(model.changes(in: .tvShows).compactMap(\.setting) == [
            .speechEnhancement, .nightMode, .heightLevel, .tvDialogSync, .bass, .treble, .loudness, .trueplay,
            .subLevel, .surroundLevel, .musicSurroundLevel, .musicSurroundMode, .volume,
        ])
    }

    @Test func newSettingsStartWhereTheSpeakerIs() async {
        let model = makeModel(state: SonosLiveState(
            volume: 12, bass: 2, treble: -1, loudness: true, heightLevel: 2, trueplay: true, isTrueplayTuned: true,
            musicSurroundMode: 1))
        await model.runSearch()
        model.choose(arcRoom)
        await model.refreshLive()
        for setting in [SonosSetting.bass, .treble, .loudness, .heightLevel, .trueplay, .musicSurroundMode] {
            model.add(setting, to: .movies)
        }
        #expect(model.value(of: .bass, in: .movies) == 2)
        #expect(model.value(of: .treble, in: .movies) == -1)
        #expect(model.value(of: .loudness, in: .movies) == 1)
        #expect(model.value(of: .heightLevel, in: .movies) == 2)
        #expect(model.value(of: .trueplay, in: .movies) == 1)
        #expect(model.value(of: .musicSurroundMode, in: .movies) == 1)
    }

    @Test func trueplayIsNotOfferedToARoomThatIsNotTuned() async {
        let model = makeModel(state: SonosLiveState(volume: 12, trueplay: false, isTrueplayTuned: false))
        await model.runSearch()
        model.choose(arcRoom)
        await model.refreshLive()
        #expect(model.isTrueplayUntuned)
        #expect(model.addable(in: .movies).contains(.trueplay))
        #expect(!model.canAdd(.trueplay, in: .movies))
        #expect(model.canAdd(.bass, in: .movies))
        #expect(model.canAddAny(in: .movies))

        model.add(.trueplay, to: .movies)
        #expect(model.value(of: .trueplay, in: .movies) == nil)

        for setting in SonosSettingInfo.order where setting != .trueplay {
            model.add(setting, to: .movies)
        }
        #expect(model.addable(in: .movies) == [.trueplay])
        #expect(!model.canAddAny(in: .movies))
        let added = model.changes(in: .movies).compactMap(\.setting)
        let layout = SonosTableLayout.make(isNight: false, settings: added, canAdd: model.canAddAny(in: .movies))
        #expect(!layout.rows.contains(.add))
    }

    @Test func formatLabelStepsThroughItsThreeStates() {
        let model = makeModel()
        #expect(model.formatLabelMode == .whenItChanges)
        model.cycleFormatLabelMode()
        #expect(model.formatLabelMode == .always)
        model.cycleFormatLabelMode()
        #expect(model.formatLabelMode == .never)
        #expect(!model.profiles.showFormatLabel)
        model.cycleFormatLabelMode()
        #expect(model.formatLabelMode == .whenItChanges)
        #expect(model.profiles.showFormatLabel)
    }

    @Test func valuesReadAsTheMockWritesThem() {
        #expect(SonosSettingInfo.info(for: .bass).numberText(-3) == "−3")
        #expect(SonosSettingInfo.info(for: .heightLevel).numberText(2) == "+2")
        #expect(SonosSettingInfo.info(for: .tvDialogSync).numberText(0) == "0")
        #expect(SonosSettingInfo.info(for: .musicSurroundMode).words[1] != nil)
        #expect(SonosSettingInfo.info(for: .loudness).words.count == 2)
        #expect(SonosSetting.musicSurroundMode.isTwoState && !SonosSetting.bass.isTwoState)
    }

    @Test func roomSummaryCountsRepeats() {
        #expect(SonosRoomSummary.members(["Arc Ultra", "Era 300", "Era 300", "Sub 4", "Sub 4"], fallback: "x") == "Arc Ultra · 2 Era 300 · 2 Sub 4")
        #expect(SonosRoomSummary.members([], fallback: "Play:5") == "Play:5")
        // Satellites arrive in topology order; the room's own speaker leads and the subs go last.
        #expect(SonosRoomSummary.room(model: "Arc Ultra", satellites: ["Sub 4", "Era 300", "Era 300", "Sub 4"])
            == "Arc Ultra · 2 Era 300 · 2 Sub 4")
        #expect(SonosRoomSummary.room(model: "Play:5", satellites: []) == "Play:5")
        #expect(SonosRoomSummary.members(["Play:5"], fallback: "x") == "Play:5")
    }
}

private enum SonosModelDefaults {
    static let limit = SonosSettingsModel.fallbackStart(.volumeLimit)
}
#endif
