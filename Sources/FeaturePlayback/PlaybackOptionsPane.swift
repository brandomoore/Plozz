#if canImport(SwiftUI) && canImport(UIKit)
import CoreUI
import CoreModels
import SwiftUI

struct PlaybackOptionsPane: View {
    static let zoomSlot = 0
    static let speedSlot = 2
    static let upscalingSlot = 4
    static let versionSlot = 5
    static let multiviewSlot = 6
    static let ambientSlot = 7
    static let circadianSlot = 8
    static let circadianOnSlot = 0
    static let circadianOffSlot = 7
    static let circadianScheduleSlot = 3
    static let circadianLocationSlot = 6
    static var customSlot: Int { modeSlot(.custom) }

    static func modeSlot(_ mode: PlayerVideoZoom.Mode) -> Int { 10 + mode.rawValue }

    let model: PlayerControlsModel
    let zoom: PlayerVideoZoomModel
    let palette: ThemePalette
    let actions: PlayerOptionsActions
    let screen: PlayerControls.PlaybackScreen
    @FocusState.Binding var focus: PlayerControls.FocusSlot?
    @Environment(\.locale) private var locale
    var additionalRows: [PlayerOptionsRowSpec] = []
    var entrySlot: Int?
    let openScreen: (PlayerControls.PlaybackScreen) -> Void

    var body: some View {
        let rows = rows
        PlayerOptionsInputScope(
            screen: screen, rows: rows, focus: $focus,
            content: content(rows: rows)
        )
    }

    @ViewBuilder
    private func content(rows: [PlayerOptionsRowSpec]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if screen == .circadianLocation, let profile = model.circadian, profile.settings.isEnabled {
                PlayerMenuRowStack(rows: NightShiftRegion.sortedCatalog.enumerated().map { index, region in
                    PlayerControls.TrackRow(id: index, header: nil, title: Text(verbatim: region.name), subtitle: nil,
                                            isSelected: profile.region == region, isToggle: false, action: {
                        guard model.circadian === profile, profile.settings.isEnabled, profile.settings.scheduleMode == .solar else { return }
                        profile.settings.regionID = region.id
                        openScreen(.circadian)
                    })
                }, palette: palette, focus: $focus)
            }
            if screen == .upscaling {
                PlayerMenuRowStack(rows: VideoUpscaling.allCases.enumerated().map { index, selection in
                    PlayerControls.TrackRow(
                        id: index, header: nil, title: Text(selection.title), subtitle: nil,
                        isSelected: model.upscaling.selection == selection, isToggle: false,
                        action: { actions.setVideoUpscaling(selection) }
                    )
                }, palette: palette, focus: $focus)
                .disabled(model.upscaling.isChanging)
                if model.upscaling.isChanging {
                    Text("Applying…")
                        .font(.caption)
                        .plozzForeground(.secondary)
                        .padding(16)
                }
            }
            if screen == .zoom {
                PlayerMenuRowStack(rows: zoom.availableModes.filter { $0 != .custom }.map { mode in
                    PlayerControls.TrackRow(
                        id: Self.modeSlot(mode), header: nil, title: Text(mode.menuTitle),
                        subtitle: nil,
                        isSelected: zoom.settings.mode == mode, isToggle: false,
                        action: {
                            zoom.settings.mode = mode
                            openScreen(.options)
                        }
                    )
                }, palette: palette, focus: $focus)
            }
            ForEach(rows) { row in
                if screen == .circadian, row.slot == Self.circadianScheduleSlot {
                    PlayerOptionsDivider()
                        .padding(.horizontal, 16)
                        .accessibilityHidden(true)
                }
                PlayerOptionsRow(row: row, palette: palette, focus: $focus)
                    .disabled(entrySlot != nil && row.slot != entrySlot)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    var rows: [PlayerOptionsRowSpec] {
        Self.rows(
            model: model, zoom: zoom, actions: actions, screen: screen,
            additionalRows: additionalRows, locale: locale, openScreen: openScreen
        )
    }

    static func rows(
        model: PlayerControlsModel, zoom: PlayerVideoZoomModel,
        actions: PlayerOptionsActions,
        screen: PlayerControls.PlaybackScreen = .options,
        additionalRows: [PlayerOptionsRowSpec] = [],
        locale: Locale = .current,
        openScreen: @escaping (PlayerControls.PlaybackScreen) -> Void
    ) -> [PlayerOptionsRowSpec] {
        if screen == .upscaling || screen == .version || screen == .circadianLocation { return [] }
        if screen == .circadian {
            guard model.engineCapabilities.contains(.videoZoom), let profile = model.circadian else { return [] }
            return circadianRows(profile, model: model, locale: locale, openScreen: openScreen)
        }
        if screen == .zoom {
            return [.init(slot: Self.customSlot, title: "Custom", kind: .number(
                value: Text(Double(zoom.settings.customPercent) / 100, format: .percent.precision(.fractionLength(0))),
                step: { zoom.setCustomPercent(zoom.settings.customPercent + $0) }
            ), isSelected: zoom.settings.mode == .custom)]
        }
        var rows = additionalRows
        if model.engineCapabilities.contains(.videoZoom) {
            rows.append(.init(slot: Self.zoomSlot, title: "Zoom Mode", kind: .submenu(
                summary: Text(zoom.settings.mode.title),
                open: { openScreen(.zoom) }
            )))
            if let profile = zoom.profileSettings {
                rows.append(.init(slot: Self.ambientSlot, title: "Ambient Mode", kind: .toggle(
                    isOn: profile.settings.ambientMode, flip: { profile.settings.ambientMode.toggle() }
                )))
            }
            if model.circadian != nil {
                rows.append(.init(slot: circadianSlot, title: "Circadian Mode", kind: .submenu(
                    summary: Text(verbatim: ""), open: { openScreen(.circadian) }
                )))
            }
        }
        if model.engineCapabilities.contains(.playbackSpeed) {
            rows.append(.init(slot: Self.speedSlot, title: "Speed", kind: .number(
                value: Text(verbatim: PlayerControls.speedLabel(model.playbackSpeed)),
                step: { delta in
                    let index = PlayerControls.nearestSpeedIndex(model.playbackSpeed)
                    let next = min(max(index + delta, 0), PlayerControls.speedGridCount - 1)
                    actions.setPlaybackSpeed(PlayerControls.speedGridValue(next))
                }
            )))
        }
        if model.upscaling.isAvailable {
            rows.append(.init(slot: Self.upscalingSlot, title: "Upscaling", kind: .submenu(
                summary: Text(model.upscaling.selection.title), open: { openScreen(.upscaling) }
            )))
        }
        if model.profile7.isAvailable {
            func step(_ delta: Int) {
                let modes = DolbyVisionProfile7Mode.allCases
                guard let index = modes.firstIndex(of: model.profile7.selection) else { return }
                actions.setDolbyVisionProfile7(modes[(index + delta + modes.count) % modes.count])
            }
            rows.append(.init(slot: 3, title: "Dolby Vision Profile 7", kind: .choice(
                value: Text(model.profile7.selection.title), prev: { step(-1) }, next: { step(1) }
            )))
        }
        if model.versions.isAvailable {
            rows.append(.init(slot: Self.versionSlot, title: "Version", kind: .submenu(
                summary: Text(verbatim: ""), open: { openScreen(.version) }
            )))
        }
        return rows
    }

    private static func circadianRows(
        _ profile: NightShiftSettingsModel, model: PlayerControlsModel, locale: Locale,
        openScreen: @escaping (PlayerControls.PlaybackScreen) -> Void
    ) -> [PlayerOptionsRowSpec] {
        var rows = [true, false].map { enabled in
            PlayerOptionsRowSpec(slot: enabled ? circadianOnSlot : circadianOffSlot, title: enabled ? "On" : "Off", kind: .action {
                guard model.circadian === profile else { return }
                profile.settings.isEnabled = enabled
            }, isSelected: profile.settings.isEnabled == enabled)
        }
        guard profile.settings.isEnabled else { return rows }
        let modes = NightShiftScheduleMode.allCases
        func stepSchedule(_ delta: Int) {
            guard model.circadian === profile, profile.settings.isEnabled,
                  let index = modes.firstIndex(of: profile.settings.scheduleMode) else { return }
            profile.settings.scheduleMode = modes[(index + delta + modes.count) % modes.count]
        }
        let mode = profile.settings.scheduleMode
        let schedule = PlayerOptionsRowSpec(slot: circadianScheduleSlot, title: "Schedule", kind: .choice(
            value: Text(mode == .solar ? profile.scheduleMenuLabel(locale: locale) : mode.displayName),
            prev: { stepSchedule(-1) }, next: { stepSchedule(1) }
        ))
        rows.append(schedule)
        switch mode {
        case .alwaysOn:
            break
        case .solar:
            rows.append(.init(slot: circadianLocationSlot, title: "Location", kind: .submenu(
                summary: Text(verbatim: profile.region.name), open: {
                    guard model.circadian === profile, profile.settings.isEnabled, profile.settings.scheduleMode == .solar else { return }
                    openScreen(.circadianLocation)
                }
            )))
        case .manual:
            func clock(_ slot: Int, _ title: LocalizedStringResource, _ key: WritableKeyPath<NightShiftSettings, Int>) -> PlayerOptionsRowSpec {
                .init(slot: slot, title: title, kind: .number(value: Text(verbatim: profile.clockLabel(
                    minutes: profile.settings[keyPath: key], locale: locale
                )), step: { delta in
                    guard model.circadian === profile, profile.settings.isEnabled, profile.settings.scheduleMode == .manual else { return }
                    let base = NightShiftSettingsModel.nearestManualClockOption(to: profile.settings[keyPath: key])
                    profile.settings[keyPath: key] = (base + (delta * NightShiftSettingsModel.manualStepMinutes) % 1440 + 1440) % 1440
                }))
            }
            rows += [clock(4, "Turns on", \.manualOnMinutes), clock(5, "Turns off", \.manualOffMinutes)]
        }
        func choice<Value: Equatable>(
            _ slot: Int, _ title: LocalizedStringResource, _ key: WritableKeyPath<NightShiftSettings, Value>,
            _ choices: [Value], _ name: KeyPath<Value, LocalizedStringResource>
        ) -> PlayerOptionsRowSpec {
            func step(_ delta: Int) {
                guard model.circadian === profile, profile.settings.isEnabled,
                      let index = choices.firstIndex(of: profile.settings[keyPath: key]) else { return }
                let next = min(choices.count - 1, max(0, index + delta))
                if index != next { profile.settings[keyPath: key] = choices[next] }
            }
            return .init(slot: slot, title: title, kind: .choice(
                value: Text(profile.settings[keyPath: key][keyPath: name]), prev: { step(-1) }, next: { step(1) }
            ))
        }
        return rows + [choice(1, "Warmth", \.warmth, NightShiftWarmth.allCases, \.displayName),
                       choice(2, "Darkness", \.dimness, NightShiftDimness.allCases, \.displayName)]
    }
}
#endif
