import Foundation
import CoreModels

public struct SonosProfileApplier: Sendable {
    public static let startVolumeCap = 40

    public struct Write: Sendable, Equatable {
        public let setting: SonosSetting
        public let value: Int

        public init(setting: SonosSetting, value: Int) {
            self.setting = setting
            self.value = value
        }
    }

    private let controller: SonosControlling

    public init(controller: SonosControlling) {
        self.controller = controller
    }

    public static func restoreWrites(snapshot: SonosSettingsSnapshot, current: SonosLiveState) -> [Write] {
        SonosSetting.allCases.compactMap { setting in
            guard setting != .volume, setting != .volumeLimit,
                  let saved = snapshot[setting] else { return nil }
            let target = setting.clamped(saved)
            return current.value(for: setting) == target ? nil : Write(setting: setting, value: target)
        }
    }

    @discardableResult
    public func restore(_ snapshot: SonosSettingsSnapshot, on player: SonosPlayer) async throws -> [SonosSetting] {
        let current = try await controller.state(of: player)
        var failed: [SonosSetting] = []
        for write in Self.restoreWrites(snapshot: snapshot, current: current) {
            do {
                try await controller.set(write.setting, to: write.value, on: player)
            } catch SonosError.fault(_) {
                continue
            } catch {
                failed.append(write.setting)
            }
        }
        return failed
    }
}
