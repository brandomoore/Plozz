import CoreModels
import CoreNetworking
import Foundation

public struct SonosPlaybackChange: Sendable, Hashable {
    public var setting: SonosSetting
    public var value: Int

    public init(setting: SonosSetting, value: Int) {
        self.setting = setting
        self.value = value
    }
}

struct SonosProfileLayer: Equatable {
    private(set) var originals: [SonosSetting: Int] = [:]
    private(set) var written: [SonosSetting: Int] = [:]
    private(set) var volumeWasMuted = false

    var isEmpty: Bool { originals.isEmpty }

    mutating func plan(_ changes: [SonosPlaybackChange], state: SonosLiveState) -> [SonosPlaybackChange] {
        var writes: [SonosPlaybackChange] = []
        for change in changes {
            if change.setting == .volume {
                guard change.value < state.volume else { continue }
                if originals[.volume] == nil {
                    originals[.volume] = state.volume
                    volumeWasMuted = state.isMuted
                }
                written[.volume] = change.value
                writes.append(change)
                continue
            }
            guard let current = state.value(for: change.setting), current != change.value else { continue }
            if originals[change.setting] == nil { originals[change.setting] = current }
            written[change.setting] = change.value
            writes.append(change)
        }
        return writes
    }

    mutating func recordOverride(setting: SonosSetting, original: Int, written value: Int, wasMuted: Bool = false) {
        if originals[setting] == nil {
            originals[setting] = original
            if setting == .volume { volumeWasMuted = wasMuted }
        }
        written[setting] = value
    }

    mutating func discardVolumeRestore() {
        originals[.volume] = nil
        written[.volume] = nil
        volumeWasMuted = false
    }

    func restorePlan(state: SonosLiveState?, isFresh: Bool = true) -> [SonosPlaybackChange] {
        originals.sorted { $0.key.rawValue < $1.key.rawValue }.compactMap { setting, value in
            if setting == .volume {
                guard isFresh, let state, !state.isMuted, !volumeWasMuted,
                      state.volume == written[.volume],
                      value <= SonosProfileApplier.startVolumeCap else { return nil }
            } else if isFresh, let now = state?.value(for: setting), let written = written[setting], now != written {
                guard setting == .speechEnhancement, now == 1, written > 1 else { return nil }
            }
            return SonosPlaybackChange(setting: setting, value: value)
        }
    }
}

struct SonosBarScale {
    let maximum: Double

    init(_ percent: Int?) {
        maximum = percent.flatMap { (1..<100).contains($0) ? Double($0) / 100 : nil } ?? 1
    }

    func position(_ level: Int) -> Double {
        maximum * (Double(min(100, max(0, level))) / 100)
    }
}

public enum SonosToast: Sendable, Equatable {
    case volume(
        room: String, level: Int, isMuted: Bool, badges: [MediaBadge],
        nightLimit: Int?, nightUntil: String?
    )
    case nightOn(until: String, nightSound: Bool, subLevel: Int?, volumeLimit: Int?)
}

#if canImport(UIKit)
extension PlayerControlsModel {
    var selectedAudioBadges: [MediaBadge] { audioOptions.first(where: \.isSelected)?.badges ?? [] }
}
#endif
