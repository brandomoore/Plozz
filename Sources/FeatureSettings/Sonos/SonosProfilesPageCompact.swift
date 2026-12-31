#if canImport(SwiftUI) && !os(tvOS)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

struct SonosProfilesPage: View {
    @Bindable var model: SonosSettingsModel
    let onFind: () -> Void
    let onRemoveRoom: () -> Void
    @State private var confirmsRemoval = false

    var body: some View {
        GroupedSettingsPage(verbatim: "Sonos", backIdentifier: "sonos-settings-back") {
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

private struct SonosProfileSections: View {
    @Bindable var model: SonosSettingsModel
    let tab: SonosTab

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
            SettingsSectionGroup("Settings") { rows }
                .opacity(isOn ? 1 : 0.45)
        } else {
            SettingsSectionGroup {
                header
                rows
            }
        }
        if !changes.isEmpty {
            SettingsSectionGroup {
                Button(role: .destructive) { model.clear(tab) } label: {
                    SettingsRowLabel(
                        icon: nil,
                        title: Text("Clear \(Text(tab.title))", comment: "Button that clears all sound profile settings for the selected tab.")
                    )
                }
                .settingsActionRow()
                .accessibilityIdentifier("sonos-clear")
            }
        }
    }

    private static func hourText(_ hour: Int) -> String {
        String(format: "%02d:00", hour)
    }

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
            SonosSettingRow(model: model, tab: tab, change: change)
                .opacity(isOn ? 1 : 0.45)
        }
        if model.canAddAny(in: tab) {
            SonosAddMenu(model: model, tab: tab)
        }
    }
}

private struct SonosSettingRow: View {
    let model: SonosSettingsModel
    let tab: SonosTab
    let change: SonosProfileChange

    private var setting: SonosSetting { change.setting ?? .volume }
    private var info: SonosSettingInfo { .info(for: setting) }

    var body: some View {
        SettingsStepper(
            options: info.options,
            selection: Binding(
                get: { change.value },
                set: { model.set(setting, to: $0, in: tab) }),
            label: info.name,
            textTitle: { valueText($0) }
        )
        .contextMenu {
            Button(role: .destructive) {
                model.remove(setting, from: tab)
            } label: {
                Label {
                    Text("Remove from \(Text(tab.title))", comment: "Context menu action removing a setting from a Sonos profile tab.")
                } icon: {
                    Image(systemName: "minus.circle")
                }
            }
        }
    }

    private func valueText(_ value: Int) -> Text {
        if let word = info.words[value] { return Text(word) }
        return Text(verbatim: info.numberText(value) ?? String(value))
    }
}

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
        .accessibilityIdentifier("sonos-add-setting")
    }

    @ViewBuilder private func group(_ group: SonosSettingInfo.Group, in addable: [SonosSetting]) -> some View {
        let members = addable.filter { SonosSettingInfo.info(for: $0).group == group }
        if !members.isEmpty {
            Section {
                ForEach(members, id: \.self) { setting in
                    let canAdd = model.canAdd(setting, in: tab)
                    Button { model.add(setting, to: tab) } label: {
                        Text(SonosSettingInfo.info(for: setting).name)
                        if canAdd {
                            if let now = nowText(setting) { now }
                        } else {
                            Text("not tuned yet")
                        }
                    }
                    .disabled(!canAdd)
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
        if let word = info.words[value] {
            return Text("now \(Text(word))", comment: "Current live value hint next to an addable Sonos setting.")
        }
        return Text("now \(info.numberText(value) ?? String(value))", comment: "Current live numeric value hint next to an addable Sonos setting.")
    }
}
#endif
