import Foundation
import CoreModels

/// Decides what to write to the speaker when a kind of video starts and what to
/// put back afterwards. The planning is pure; `apply` / `restore` only drive a
/// `SonosControlling`.
public struct SonosProfileApplier: Sendable {
    /// Plozz never raises the volume above this on its own.
    public static let startVolumeCap = 40

    public struct Write: Sendable, Equatable {
        public let setting: SonosSetting
        public let value: Int

        public init(setting: SonosSetting, value: Int) {
            self.setting = setting
            self.value = value
        }
    }

    public struct Outcome: Sendable, Equatable {
        /// Speaker values from before Plozz's first unrestored change; persist as `SonosSoundProfiles.before`.
        public let snapshot: SonosSettingsSnapshot
        public let applied: [Write]
        public let failed: [SonosSetting]
    }

    private let controller: SonosControlling

    public init(controller: SonosControlling) {
        self.controller = controller
    }

    // MARK: Pure planning

    /// Changes for `kind`, with the night profile layered on top while `nightActive`.
    /// Later entries win per setting; "Don't change" rows are dropped.
    public static func desiredChanges(
        for kind: SonosProfileKind,
        profiles: SonosSoundProfiles,
        nightActive: Bool
    ) -> [Write] {
        var rows = profiles.changes(for: kind)
        if nightActive, kind != .night { rows += profiles.changes(for: .night) }
        var order: [SonosSetting] = []
        var values: [SonosSetting: Int] = [:]
        for row in rows {
            guard let setting = row.setting else { continue }
            if values[setting] == nil { order.append(setting) }
            values[setting] = setting.clamped(row.value)
        }
        return order.compactMap { setting in values[setting].map { Write(setting: setting, value: $0) } }
    }

    /// What to write now: skips settings the speaker doesn't report, values already
    /// in place, and keeps volume from being raised past `startVolumeCap`.
    public static func writes(
        for desired: [Write],
        current: SonosLiveState
    ) -> [Write] {
        desired.compactMap { write in
            guard let now = current.value(for: write.setting) else { return nil }
            var target = write.value
            if write.setting == .volume {
                target = min(target, max(now, startVolumeCap))
            }
            return target == now ? nil : Write(setting: write.setting, value: target)
        }
    }

    /// Writes that put `snapshot` back, skipping values already in place. A value the speaker did not report this time
    /// is written all the same: it was read from this speaker once, and skipping it would lose it.
    public static func restoreWrites(snapshot: SonosSettingsSnapshot, current: SonosLiveState) -> [Write] {
        SonosSetting.allCases.compactMap { setting in
            guard let saved = snapshot[setting] else { return nil }
            let target = setting.clamped(saved)
            return current.value(for: setting) == target ? nil : Write(setting: setting, value: target)
        }
    }

    // MARK: Driving the speaker

    /// Applies `kind`'s profile. Settings changed by a previous kind and not touched
    /// by this one are put back first, so profiles don't accumulate. `existing` is
    /// the persisted `before` snapshot, if any.
    public func apply(
        kind: SonosProfileKind,
        profiles: SonosSoundProfiles,
        nightActive: Bool,
        on player: SonosPlayer,
        existing: SonosSettingsSnapshot? = nil
    ) async throws -> Outcome {
        let current = try await controller.state(of: player)
        let desired = Self.desiredChanges(for: kind, profiles: profiles, nightActive: nightActive)
        let desiredSettings = Set(desired.map(\.setting))

        var snapshot = existing ?? SonosSettingsSnapshot()
        var failed: [SonosSetting] = []

        // Put back anything an earlier kind changed that this one leaves alone.
        let stale = SonosSettingsSnapshot(snapshot.values.filter { !desiredSettings.contains($0.key) })
        for write in Self.restoreWrites(snapshot: stale, current: current) {
            do {
                try await controller.set(write.setting, to: write.value, on: player)
            } catch {
                failed.append(write.setting)
            }
        }
        for setting in stale.values.keys where !failed.contains(setting) { snapshot[setting] = nil }

        // Remember "before" once per setting; never overwrite with our own value.
        for write in desired where snapshot[write.setting] == nil {
            if let now = current.value(for: write.setting) { snapshot[write.setting] = now }
        }

        var applied: [Write] = []
        for write in Self.writes(for: desired, current: current) {
            do {
                try await controller.set(write.setting, to: write.value, on: player)
                applied.append(write)
            } catch {
                failed.append(write.setting)
            }
        }
        return Outcome(snapshot: snapshot, applied: applied, failed: failed)
    }

    /// Puts every value in `snapshot` back ("Restore speaker now" / playback ended).
    /// Returns the settings that could not be restored.
    @discardableResult
    public func restore(_ snapshot: SonosSettingsSnapshot, on player: SonosPlayer) async throws -> [SonosSetting] {
        let current = try await controller.state(of: player)
        var failed: [SonosSetting] = []
        for write in Self.restoreWrites(snapshot: snapshot, current: current) {
            do {
                try await controller.set(write.setting, to: write.value, on: player)
            } catch SonosError.fault(_) {
                // The speaker refused it (a sub that is gone, say): trying again would never work.
            } catch {
                failed.append(write.setting)
            }
        }
        return failed
    }
}
