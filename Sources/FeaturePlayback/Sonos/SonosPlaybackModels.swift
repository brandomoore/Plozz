import CoreModels
import CoreNetworking
import Foundation

/// One setting a sound profile writes while a title plays (bools are 0/1).
public struct SonosPlaybackChange: Sendable, Hashable {
    public var setting: SonosSetting
    public var value: Int

    public init(setting: SonosSetting, value: Int) {
        self.setting = setting
        self.value = value
    }
}

/// What one profile layer changed on the speaker, so it can be put back exactly.
///
/// Originals are recorded before the first write of a setting and never overwritten, and
/// volume is only ever lowered: a profile can never make the room louder.
struct SonosProfileLayer: Equatable {
    private(set) var originals: [SonosSetting: Int] = [:]
    /// What Plozz wrote last, to tell its own values from ones changed since.
    private(set) var written: [SonosSetting: Int] = [:]

    var isEmpty: Bool { originals.isEmpty }

    /// The writes needed to bring the speaker to `changes`, recording what to restore.
    mutating func plan(_ changes: [SonosPlaybackChange], state: SonosLiveState) -> [SonosPlaybackChange] {
        var writes: [SonosPlaybackChange] = []
        for change in changes {
            if change.setting == .volume {
                guard change.value < state.volume else { continue }
                if originals[.volume] == nil { originals[.volume] = state.volume }
                written[.volume] = change.value
                writes.append(change)
                continue
            }
            // A value the speaker did not report could not be put back afterwards, so it is left alone.
            guard let current = state.value(for: change.setting), current != change.value else { continue }
            if originals[change.setting] == nil { originals[change.setting] = current }
            written[change.setting] = change.value
            writes.append(change)
        }
        return writes
    }

    /// The writes that undo this layer. A setting is only put back when nobody has moved it
    /// since, so a deliberate change during the film wins. With an old reading (`isFresh` false)
    /// that is only judged for the volume; the rest is written, and owed when it gets no answer.
    func restorePlan(state: SonosLiveState?, isFresh: Bool = true) -> [SonosPlaybackChange] {
        originals.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { setting, value in
            if setting == .volume {
                guard let state, state.volume == written[.volume] else { return nil }
            } else if isFresh, let now = state?.value(for: setting), let written = written[setting], now != written {
                // Speakers without graded speech enhancement store 1 for any level.
                guard setting == .speechEnhancement, now == 1, written > 1 else { return nil }
            }
            return SonosPlaybackChange(setting: setting, value: value)
        }
    }
}

/// Slider values are relative to the speaker's output ceiling, including the Night tick.
struct SonosBarScale {
    let maximum: Double

    init(_ percent: Int?) {
        maximum = percent.flatMap { (1..<100).contains($0) ? Double($0) / 100 : nil } ?? 1
    }

    func position(_ level: Int) -> Double {
        maximum * (Double(min(100, max(0, level))) / 100)
    }
}

/// What the on-screen toast shows. Pure data: the view turns it into text.
public enum SonosToast: Sendable, Equatable {
    /// Only the selected audio track can describe the content, not the speaker input signal.
    case volume(
        room: String, level: Int, isMuted: Bool, badges: [MediaBadge],
        nightLimit: Int?, nightUntil: String?
    )
    /// Night was switched on, and what it changed.
    case nightOn(until: String, nightSound: Bool, subLevel: Int?, volumeLimit: Int?)
}

#if canImport(UIKit)
extension PlayerControlsModel {
    var selectedAudioBadges: [MediaBadge] { audioOptions.first(where: \.isSelected)?.badges ?? [] }
}
#endif
