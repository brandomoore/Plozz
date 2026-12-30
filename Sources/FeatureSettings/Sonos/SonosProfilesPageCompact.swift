#if canImport(SwiftUI) && !os(tvOS)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

/// The A3 Clean settings page: the room, a tab per kind of sound profile (and "Now"), and one table.
struct SonosProfilesPage: View {
    @Bindable var model: SonosSettingsModel
    let onFind: () -> Void
    let onRemoveRoom: () -> Void
    @State private var confirmsRemoval = false

    var body: some View {
        GroupedSettingsPage(title: "Sonos", backIdentifier: "sonos-settings-back") {
            SonosRoomHeader(room: model.room, roomName: model.roomName)
            SonosTabBar(model: model)
            if model.tab == .now {
                SonosNowSections(model: model, onFind: onFind, onRemoveRoom: { confirmsRemoval = true })
            } else {
                SonosProfileSections(model: model, tab: model.tab)
            }
        }
        .sonosRemovalConfirmation(isPresented: $confirmsRemoval, onRemove: onRemoveRoom)
        .task { await model.pollLive() }
    }
}

/// The room is the page: the room's name large and the speaker's name under it.
private struct SonosRoomHeader: View {
    let room: SonosPlayer?
    let roomName: String?

    var body: some View {
        VStack(spacing: 10) {
            if let roomName {
                Text(verbatim: roomName).font(.title3.weight(.semibold))
            }
            if let room {
                Text(verbatim: room.modelName).font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Looking for your Sonos…").font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct SonosTabBar: View {
    let model: SonosSettingsModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(SonosTab.allCases, id: \.self) { tab in
                    Button { model.tab = tab } label: {
                        HStack(spacing: 8) {
                            if tab == .night { Image(systemName: "moon").accessibilityHidden(true) }
                            Text(tab.title)
                        }
                        .padding(.horizontal, 6)
                    }
                    .buttonStyle(PlozzSeasonTabStyle(isSelected: model.tab == tab))
                    .accessibilityAddTraits(model.tab == tab ? .isSelected : [])
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
        }
        .scrollClipDisabled()
    }
}

// MARK: - Now

/// Now: the same table, read from the speaker, with the three things Plozz shows on screen.
private struct SonosNowSections: View {
    @Bindable var model: SonosSettingsModel
    let onFind: () -> Void
    let onRemoveRoom: () -> Void

    var body: some View {
        SettingsSectionGroup {
            SettingsRowLabel(icon: "speaker.wave.2", title: "Volume", trailing: {
                Text(verbatim: model.liveState.map { String($0.volume) } ?? "–").settingsRowSecondary()
            })
            SettingsRowLabel(icon: "waveform", title: "Receiving", trailing: {
                Text(verbatim: model.liveState?.format ?? "–").settingsRowSecondary()
            })
        } footer: {
            Text("Read from the speaker once a second while Plozz is open. Nothing on this tab changes it.")
        }
        SettingsSectionGroup {
            Toggle("Show the volume on screen", isOn: $model.showsVolumeOnScreen)
            Button { model.cycleFormatLabelMode() } label: {
                SettingsRowLabel(icon: nil, title: "Show the format label", trailing: {
                    switch model.formatLabelMode {
                    case .whenItChanges: Text("When it changes").settingsRowSecondary()
                    case .always: Text("Always").settingsRowSecondary()
                    case .never: Text("Never").settingsRowSecondary()
                    }
                })
            }
            .settingsActionRow()
            Button { Task { await model.restoreNow() } } label: {
                SettingsRowLabel(icon: "arrow.uturn.backward", title: "Restore speaker now")
            }
            .settingsActionRow()
            .accessibilityIdentifier("sonos-restore")
        } footer: {
            if model.restoreFailed { Text("Couldn’t reach the speaker.") }
        }
        SettingsSectionGroup {
            Button(action: onFind) {
                SettingsRowLabel(icon: "magnifyingglass", title: "Find my Sonos")
            }
            .settingsActionRow()
            .accessibilityIdentifier("sonos-find")
            Button(role: .destructive, action: onRemoveRoom) {
                SettingsRowLabel(icon: "minus.circle", title: "Remove Sonos")
            }
            .settingsActionRow()
            .accessibilityIdentifier("sonos-remove")
        }
    }
}

// MARK: - A sound profile

private struct SonosProfileSections: View {
    @Bindable var model: SonosSettingsModel
    let tab: SonosTab
    /// tvOS rows open in place on Select; this is the one that is open.
    @State private var openSetting: SonosSetting?

    private var isOn: Bool { model.isOn(tab) }
    private var changes: [SonosProfileChange] { model.changes(in: tab) }

    var body: some View {
        if tab == .night {
            SettingsSectionGroup { header }
            SettingsSectionGroup("Schedule") {
                SettingsStepper(
                    options: Array(0..<24),
                    selection: Binding(get: { model.nightStartHour }, set: { model.setNightStartHour($0) }), wraps: true,
                    label: "Starts", verbatimTitle: Self.hourText)
                SettingsStepper(
                    options: Array(0..<24),
                    selection: Binding(get: { model.nightEndHour }, set: { model.setNightEndHour($0) }), wraps: true,
                    label: "Ends", verbatimTitle: Self.hourText)
            }
            .opacity(isOn ? 1 : 0.45)
            SettingsSectionGroup("Settings") { rows } footer: { hint }
                .opacity(isOn ? 1 : 0.45)
        } else {
            SettingsSectionGroup {
                header
                rows
            } footer: { hint }
        }
        if !changes.isEmpty {
            SettingsSectionGroup {
                Button(role: .destructive) { model.clear(tab) } label: {
                    SettingsRowLabel(icon: nil, title: Text("Clear \(Text(tab.title))"))
                }
                .settingsActionRow()
                .accessibilityIdentifier("sonos-clear")
            }
        }
    }

    private static func hourText(_ hour: Int) -> String {
        String(format: "%02d:00", hour)
    }

    /// The first row switches the profile on or off.
    private var header: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { model.setOn($0, for: tab) })) {
            VStack(alignment: .leading, spacing: 4) {
                Label { Text(tab.headline) } icon: { Image(systemName: tab.symbol ?? "speaker.wave.2") }
                let summary = tab.summary(isOn: isOn, changeCount: changes.count)
                (summary.map { Text($0) } ?? Text(verbatim: ""))
                    .font(SettingsRowMetrics.descriptionFont)
                    .settingsRowSecondary()
            }
        }
        .accessibilityIdentifier("sonos-profile-switch")
    }

    @ViewBuilder private var rows: some View {
        ForEach(changes) { change in
            SonosSettingRow(model: model, tab: tab, change: change, openSetting: $openSetting)
                .opacity(isOn ? 1 : 0.45)
        }
        if !model.addable(in: tab).isEmpty {
            SonosAddMenu(model: model, tab: tab)
        }
    }

    @ViewBuilder private var hint: some View {
        #if os(tvOS)
        if !changes.isEmpty { Text("Hold Select to remove a setting") }
        #endif
    }
}

/// One setting the profile changes: its name and value at rest; Select opens it in place, ← → change it.
private struct SonosSettingRow: View {
    let model: SonosSettingsModel
    let tab: SonosTab
    let change: SonosProfileChange
    @Binding var openSetting: SonosSetting?

    private var setting: SonosSetting { change.setting ?? .volume }
    private var info: SonosSettingInfo { .info(for: setting) }

    var body: some View {
        content
            .contextMenu {
                Button(role: .destructive) {
                    model.remove(setting, from: tab)
                } label: {
                    Label {
                        Text("Remove from \(Text(tab.title))")
                    } icon: {
                        Image(systemName: "minus.circle")
                    }
                }
            }
    }

    @ViewBuilder private var content: some View {
        #if os(tvOS)
        if openSetting == setting {
            stepper.sonosExitCommand { openSetting = nil }
        } else {
            Button { openSetting = setting } label: {
                SettingsRowLabel(icon: nil, title: Text(info.name), trailing: {
                    HStack(spacing: 10) {
                        valueText(change.value).font(.caption).settingsRowSecondary()
                        Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).settingsRowSecondary()
                    }
                })
            }
            .accessibilityValue(valueText(change.value))
        }
        #else
        stepper
        #endif
    }

    private var stepper: some View {
        SettingsStepper(
            options: info.options,
            selection: Binding(
                get: { change.value },
                set: { model.set(setting, to: $0, in: tab) }),
            label: info.name,
            textTitle: { valueText($0) })
    }

    private func valueText(_ value: Int) -> Text {
        if let word = info.words[value] { return Text(word) }
        return Text(verbatim: info.numberText(value) ?? String(value))
    }
}

/// "Add a setting": a list of what the speaker can take, each starting where the speaker is now.
private struct SonosAddMenu: View {
    let model: SonosSettingsModel
    let tab: SonosTab

    var body: some View {
        let addable = model.addable(in: tab)
        Menu {
            group(.speaker, in: addable)
            group(.sub, in: addable)
            group(.surrounds, in: addable)
            group(.volume, in: addable)
        } label: {
            SettingsRowLabel(icon: "plus", title: "Add a setting")
        }
        #if os(tvOS)
        .menuStyle(.button)
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        #endif
        .accessibilityIdentifier("sonos-add-setting")
    }

    @ViewBuilder private func group(_ group: SonosSettingInfo.Group, in addable: [SonosSetting]) -> some View {
        let members = addable.filter { SonosSettingInfo.info(for: $0).group == group }
        if !members.isEmpty {
            Section {
                ForEach(members, id: \.self) { setting in
                    Button { model.add(setting, to: tab) } label: {
                        Text(SonosSettingInfo.info(for: setting).name)
                        if let now = nowText(setting) { now }
                    }
                }
            } header: {
                title(for: group)
            }
        }
    }

    private func title(for group: SonosSettingInfo.Group) -> Text {
        switch group {
        case .speaker: Text(verbatim: model.room?.modelName ?? "")  // l10n:content — the speaker's own name
        case .sub: Text("Sub")
        case .surrounds: Text("Surrounds")
        case .volume: Text("Volume")
        }
    }

    private func nowText(_ setting: SonosSetting) -> Text? {
        guard let value = model.liveValue(for: setting) else { return nil }
        let info = SonosSettingInfo.info(for: setting)
        if let word = info.words[value] { return Text("now \(Text(word))") }
        return Text("now \(info.numberText(value) ?? String(value))")
    }
}
#endif
