#if canImport(SwiftUI) && os(tvOS)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

struct SonosProfilesPage: View {
    @Bindable var model: SonosSettingsModel
    let onFind: () -> Void
    let onRemoveRoom: () -> Void

    @State private var confirmsRemoval = false
    @State private var open: SonosRowID?
    @State private var adding = false
    @State private var focusedRow: SonosRowID?
    @State private var focusRequest: SonosRowID?
    @FocusState private var tabFocus: SonosTab?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tab: SonosTab { model.tab }
    private var isOff: Bool { tab != .now && !model.isOn(tab) }
    private var settings: [SonosSetting] { model.changes(in: tab).compactMap(\.setting) }
    private var layout: SonosTableLayout {
        SonosTableLayout.make(isNight: tab == .night, settings: settings, canAdd: model.canAddAny(in: tab))
    }
    private var isTwoColumn: Bool { tab != .now && layout.isTwoColumn }

    var body: some View {
        let ink = SonosInk(scheme: scheme)
        VStack(spacing: 0) {
            room(ink)
            tabs(ink)
                .padding(.top, 44)
            VStack(spacing: 18) {
                SonosTable(
                    model: model, tab: tab, open: $open, adding: $adding, focusedRow: $focusedRow,
                    focusRequest: $focusRequest, onRemove: remove, onFind: onFind,
                    onRemoveRoom: { confirmsRemoval = true }, reduceTransparency: reduceTransparency,
                    reduceMotion: reduceMotion)
                if tab == .now {
                    (model.restoreFailed
                        ? Text("Couldn’t reach the speaker.")
                        : Text("Read from the speaker once a second while Plozz is open. Nothing on this tab changes it."))
                        .font(PlozzTypography.font(size: 20, weight: .regular))
                        .foregroundStyle(ink.text(SonosInk.tertiary))
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .focusSection()
            .padding(.top, 24)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 76 - 36)
        .overlay(alignment: .bottom) { bottomBar(ink).ignoresSafeArea() }
        .background { SettingsPageBackground() }
        .onChange(of: tabFocus) { _, focused in
            if let focused, focused != model.tab { model.tab = focused }
        }
        .onChange(of: model.tab) { _, _ in
            open = nil
            adding = false
        }
        .onExitCommand(perform: backAction)
        .onAppear { focusRequest = layout.rows.first ?? (tab == .now ? .showVolume : .header) }
        .sonosRemovalConfirmation(isPresented: $confirmsRemoval, onRemove: onRemoveRoom)
        .task { await model.pollLive() }
    }

    private var backAction: (() -> Void)? {
        if let row = open {
            return { open = nil; focusRequest = row }
        }
        if adding {
            return { adding = false; focusRequest = .add }
        }
        return nil
    }

    private func room(_ ink: SonosInk) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                if let name = model.roomName {
                    Text(verbatim: name)
                        .font(PlozzTypography.font(size: 52, weight: .bold))
                        .tracking(-1)
                        .frame(height: 56)
                }
                Group {
                    if let room = model.room {
                        Text(verbatim: room.modelName)
                    } else {
                        Text("Looking for your Sonos…")
                    }
                }
                .font(PlozzTypography.font(size: 23, weight: .medium))
                .foregroundStyle(ink.text(0.4))
                .frame(height: 28)
            }
            .opacity(isOff ? 0.45 : 1)
            .accessibilityElement(children: .combine)
        }
    }

    private func tabs(_ ink: SonosInk) -> some View {
        HStack(spacing: 4) {
            ForEach(SonosTab.allCases, id: \.self) { candidate in
                Button { moveDown() } label: {
                    HStack(spacing: 9) {
                        if candidate == .night {
                            Image(systemName: "moon")
                                .font(PlozzTypography.font(size: 23, weight: .regular))
                                .accessibilityHidden(true)
                        }
                        Text(candidate.title)
                    }
                }
                .buttonStyle(SonosTabStyle(isSelected: model.tab == candidate))
                .focused($tabFocus, equals: candidate)
                .accessibilityAddTraits(model.tab == candidate ? .isSelected : [])
                .accessibilityIdentifier("sonos-tab-\(String(describing: candidate))")
            }
        }
        .padding(6)
        .background { SonosGlass(shape: Capsule()) }
        .focusSection()
        .defaultFocus($tabFocus, model.tab, priority: .userInitiated)
    }

    private func moveDown() {
        focusRequest = layout.rows.first ?? (tab == .now ? .showVolume : .header)
    }

    private func bottomBar(_ ink: SonosInk) -> some View {
        HStack(alignment: .bottom) {
            if showsHoldHint { holdHint(ink) }
            Spacer(minLength: 0)
            if tab != .now, !settings.isEmpty {
                Button { model.clear(tab); open = nil; focusRequest = .add } label: {
                    Text("Clear \(Text(tab.title))", comment: "Button that clears all sound profile settings for the selected tab.")
                }
                .buttonStyle(SonosPillStyle(
                    height: 54, horizontalPadding: 24,
                    font: PlozzTypography.font(size: 23, weight: .medium),
                    quiet: true, focusScale: 1.05
                ))
                .accessibilityIdentifier("sonos-clear")
            }
        }
        .padding(.horizontal, isTwoColumn ? 56 : 90)
        .padding(.bottom, 50)
        .focusSection()
    }

    private var showsHoldHint: Bool {
        guard open == nil, !adding, case .setting? = focusedRow else { return false }
        return true
    }

    private func holdHint(_ ink: SonosInk) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(ink.text(0.08))
                Circle().strokeBorder(ink.text(0.28), lineWidth: 1.5)
                Circle().fill(ink.text(0.55)).frame(width: 10, height: 10)
            }
            .frame(width: 34, height: 34)
            Text("Hold Select to remove a setting")
                .font(PlozzTypography.font(size: isTwoColumn ? 18 : 20, weight: .medium))
                .multilineTextAlignment(.leading)
        }
        .foregroundStyle(ink.text(0.5))
        .frame(width: isTwoColumn ? 222 : nil, height: 54, alignment: .leading)
        .accessibilityHidden(true)
    }

    private func remove(_ setting: SonosSetting) {
        let before = layout.rows
        let index = before.firstIndex(of: .setting(setting)) ?? 0
        model.remove(setting, from: tab)
        open = nil
        let after = layout.rows
        focusRequest = after.isEmpty ? .header : after[min(index, after.count - 1)]
    }
}

private struct SonosTabStyle: ButtonStyle {
    var isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        TabBody(configuration: configuration, isSelected: isSelected)
    }

    private struct TabBody: View {
        let configuration: Configuration
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let ink = SonosInk(scheme: scheme)
            configuration.label
                .font(PlozzTypography.font(size: 25, weight: isSelected || isFocused ? .semibold : .medium))
                .foregroundStyle(isFocused ? ink.onPlate : (isSelected ? Color.primary : ink.text(SonosInk.secondary)))
                .padding(.horizontal, 26)
                .frame(height: 56)
                .background {
                    if isFocused {
                        Capsule().fill(ink.plate).shadow(color: .black.opacity(0.4), radius: 14, y: 10)
                    } else if isSelected {
                        Capsule().fill(ink.text(0.17))
                    }
                }
                .scaleEffect(isFocused && !reduceMotion ? 1.06 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFocused)
        }
    }
}

private struct SonosTable: View {
    let model: SonosSettingsModel
    let tab: SonosTab
    @Binding var open: SonosRowID?
    @Binding var adding: Bool
    @Binding var focusedRow: SonosRowID?
    @Binding var focusRequest: SonosRowID?
    let onRemove: (SonosSetting) -> Void
    let onFind: () -> Void
    let onRemoveRoom: () -> Void
    let reduceTransparency: Bool
    let reduceMotion: Bool

    private var layout: SonosTableLayout {
        SonosTableLayout.make(
            isNight: tab == .night, settings: model.changes(in: tab).compactMap(\.setting),
            canAdd: model.canAddAny(in: tab))
    }
    private var isTwo: Bool { tab != .now && layout.isTwoColumn }

    var body: some View {
        SettingsAdjustmentFocusScope(
            content: SonosTableRows(
                model: model, tab: tab, open: $open, adding: $adding, focusedRow: $focusedRow,
                focusRequest: $focusRequest, onRemove: onRemove, onFind: onFind, onRemoveRoom: onRemoveRoom, step: step)
                .environment(\.sonosReduceTransparency, reduceTransparency)
                .environment(\.sonosReduceMotion, reduceMotion),
            screen: tab,
            adjustableRow: { open == nil ? nil : 0 },
            onMove: { direction, _ in
                switch direction {
                case .left: step(-1)
                case .right: step(1)
                default: break
                }
            }
        )
        .padding(10)
        .frame(width: isTwo ? 1340 : 1240)
        .background { SonosGlass(shape: RoundedRectangle(cornerRadius: 32, style: .continuous)) }
    }

    private func step(_ delta: Int) {
        switch open {
        case .setting(let setting):
            guard let value = model.value(of: setting, in: tab) else { return }
            model.set(setting, to: SonosSettingInfo.info(for: setting).clamped(value + delta), in: tab)
        case .start: model.setNightStartHour(model.nightStartHour + delta)
        case .end: model.setNightEndHour(model.nightEndHour + delta)
        default: break
        }
    }
}

private struct SonosTableRows: View {
    let model: SonosSettingsModel
    let tab: SonosTab
    @Binding var open: SonosRowID?
    @Binding var adding: Bool
    @Binding var focusedRow: SonosRowID?
    @Binding var focusRequest: SonosRowID?
    let onRemove: (SonosSetting) -> Void
    let onFind: () -> Void
    let onRemoveRoom: () -> Void
    let step: (Int) -> Void

    @FocusState private var focus: SonosRowID?
    @Environment(\.colorScheme) private var scheme

    private var changes: [SonosProfileChange] { model.changes(in: tab) }
    private var layout: SonosTableLayout {
        SonosTableLayout.make(
            isNight: tab == .night, settings: changes.compactMap(\.setting), canAdd: model.canAddAny(in: tab))
    }
    private var isTwo: Bool { tab != .now && layout.isTwoColumn }
    private var isOn: Bool { model.isOn(tab) }

    var body: some View {
        VStack(spacing: 0) {
            if tab == .now {
                nowRows
            } else {
                header
                if layout.sections.first?.label == nil { hairline }
                if adding {
                    SonosAddList(model: model, tab: tab, onAdd: add)
                } else {
                    rowSections.opacity(isOn ? 1 : 0.42)
                }
            }
        }
        .onChange(of: focus) { _, new in
            focusedRow = new
            if let open, new != open { self.open = nil }
        }
        .onChange(of: focusRequest) { _, request in
            guard let request else { return }
            DispatchQueue.main.async {
                focus = request
                focusRequest = nil
            }
        }
        .onChange(of: model.canAddAny(in: tab)) { _, canAdd in
            if !canAdd, adding {
                adding = false
                focusRequest = layout.rows.last ?? .header
            }
        }
    }

    private var header: some View {
        Button { model.setOn(!isOn, for: tab) } label: {
            let summary = tab.summary(isOn: isOn, changeCount: changes.count)
            SonosHeaderLabel(
                symbol: tab.symbol ?? "speaker.wave.2", title: Text(tab.headline),
                subtitle: summary.map { Text($0) } ?? Text(verbatim: ""), isOn: isOn)
        }
        .buttonStyle(SonosRowStyle(isOpen: false, cornerRadius: 24, focusScale: 1.012))
        .focused($focus, equals: .header)
        .accessibilityIdentifier("sonos-profile-switch")
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
    }

    private var hairline: some View {
        Rectangle().fill(SonosInk(scheme: scheme).text(0.075)).frame(height: 1)
            .padding(.leading, 66).padding(.trailing, 24)
            .padding(.vertical, 6)
    }

    private var rowSections: some View {
        VStack(spacing: 0) {
            ForEach(Array(layout.sections.enumerated()), id: \.offset) { _, section in
                if let label = section.label { sectionLabel(label) }
                HStack(alignment: .top, spacing: 24) {
                    ForEach(Array(section.columns.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 0) {
                            ForEach(column, id: \.self) { id in row(id) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private func sectionLabel(_ label: SonosTableLayout.Section.Label) -> some View {
        let ink = SonosInk(scheme: scheme)
        return HStack(spacing: 16) {
            Group {
                switch label {
                case .schedule: Text("Schedule")
                case .settings: Text("Settings")
                }
            }
            .font(PlozzTypography.font(size: 16, weight: .semibold))
            .tracking(1)
            .textCase(.uppercase)
            .foregroundStyle(ink.text(SonosInk.tertiary))
            Rectangle().fill(ink.text(0.075)).frame(height: 1)
        }
        .padding(.leading, isTwo ? 54 : 66).padding(.trailing, isTwo ? 18 : 24)
        .frame(height: isTwo ? 24 : 36)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func row(_ id: SonosRowID) -> some View {
        switch id {
        case .add:
            Button { adding = true } label: {
                SonosRowLabel(name: Text("Add a setting"), symbol: "plus", isCompact: isTwo, isQuiet: true)
            }
            .buttonStyle(SonosRowStyle(isOpen: false, cornerRadius: 20, focusScale: 1.012))
            .focused($focus, equals: .add)
            .accessibilityIdentifier("sonos-add-setting")
        case .start, .end:
            let hour = id == .start ? model.nightStartHour : model.nightEndHour
            Button { toggle(id) } label: {
                SonosRowLabel(
                    name: id == .start ? Text("Starts") : Text("Ends"), value: Text(verbatim: Self.hourText(hour)),
                    groove: groove(for: id), isOpen: open == id, isCompact: isTwo, showsChevron: true)
            }
            .buttonStyle(SonosRowStyle(isOpen: open == id, cornerRadius: 20, focusScale: 1.012))
            .focused($focus, equals: id)
            .accessibilityValue(Text(verbatim: Self.hourText(hour)))
            .accessibilityAdjustableAction { direction in
                open = id
                step(direction == .increment ? 1 : -1)
            }
        case .setting(let setting):
            settingRow(setting)
        default:
            EmptyView()
        }
    }

    private func settingRow(_ setting: SonosSetting) -> some View {
        let id = SonosRowID.setting(setting)
        let info = SonosSettingInfo.info(for: setting)
        let value = model.value(of: setting, in: tab) ?? info.range.lowerBound
        return Button { toggle(id) } label: {
            SonosRowLabel(
                name: Text(info.name), art: info.art, value: Self.valueText(info, value),
                groove: info.setting.isTwoState ? nil : groove(for: id), isOpen: open == id, isCompact: isTwo,
                canDecrease: value > info.range.lowerBound, canIncrease: value < info.reach, showsChevron: true)
        }
        .buttonStyle(SonosRowStyle(isOpen: open == id, cornerRadius: 20, focusScale: 1.012))
        .focused($focus, equals: id)
        .contextMenu {
            Button(role: .destructive) { onRemove(setting) } label: {
                Label {
                    Text("Remove from \(Text(tab.title))", comment: "Context menu action removing a setting from a Sonos profile tab.")
                } icon: {
                    Image(systemName: "minus")
                }
            }
        }
        .accessibilityValue(Self.valueText(info, value))
        .accessibilityHint(Text("Select to adjust. Hold Select to remove."))
        .accessibilityAdjustableAction { direction in
            model.set(setting, to: info.clamped(value + (direction == .increment ? 1 : -1)), in: tab)
        }
    }

    private func toggle(_ id: SonosRowID) {
        open = open == id ? nil : id
    }

    private func groove(for id: SonosRowID) -> SonosGrooveGeometry? {
        let length: CGFloat = isTwo ? 168 : 480
        let padding: CGFloat = isTwo ? 17 : 21
        switch id {
        case .setting(let setting):
            let info = SonosSettingInfo.info(for: setting)
            guard let value = model.value(of: setting, in: tab) else { return nil }
            return SonosGrooveGeometry(
                scale: .levels(range: info.range, signed: setting.isSigned, reach: info.reach),
                value: value, length: length, padding: padding)
        case .start, .end:
            return SonosGrooveGeometry(
                scale: .hours(from: model.nightStartHour, to: model.nightEndHour),
                value: id == .start ? model.nightStartHour : model.nightEndHour, length: length, padding: padding)
        default:
            return nil
        }
    }

    static func hourText(_ hour: Int) -> String { String(format: "%02d:00", hour) }

    static func valueText(_ info: SonosSettingInfo, _ value: Int) -> Text {
        if let word = info.words[value] { return Text(word) }
        return Text(verbatim: info.numberText(value) ?? String(value))
    }

    private func add(_ setting: SonosSetting) {
        model.add(setting, to: tab)
        adding = false
        open = .setting(setting)
        focusRequest = .setting(setting)
    }

    private var nowRows: some View {
        let ink = SonosInk(scheme: scheme)
        let live = model.liveState
        let format = live?.format.map { Self.splitFormat($0) }
        return VStack(spacing: 0) {
            SonosRowLabel(
                name: Text("Volume"), symbol: "speaker.wave.2", value: Text(verbatim: live.map { String($0.volume) } ?? "–"),
                groove: live.map {
                    SonosGrooveGeometry(
                        scale: .levels(range: 0...100, signed: false, reach: 100), value: $0.volume, length: 480, padding: 21)
                },
                isReading: true)
            SonosRowLabel(name: Text("Receiving"), symbol: "waveform", isReading: true) {
                HStack(spacing: 10) {
                    Text(verbatim: format?.main ?? "–").fontWeight(.semibold).foregroundStyle(Color.primary)
                    if let detail = format?.detail {
                        Text(verbatim: detail).foregroundStyle(ink.text(SonosInk.secondary))
                    }
                }
            }
            Rectangle().fill(ink.text(0.075)).frame(height: 1)
                .padding(.leading, 66).padding(.trailing, 24).padding(.vertical, 6)
            Button { model.showsVolumeOnScreen.toggle() } label: {
                SonosRowLabel(name: Text("Show the volume on screen"), value: model.showsVolumeOnScreen ? Text("On") : Text("Off"))
            }
            .buttonStyle(SonosRowStyle(isOpen: false, cornerRadius: 20, focusScale: 1.012))
            .focused($focus, equals: .showVolume)
            .accessibilityIdentifier("sonos-show-volume")
            Button { model.cycleFormatLabelMode() } label: {
                SonosRowLabel(name: Text("Show the format label"), value: Self.formatModeText(model.formatLabelMode), isWideValue: true)
            }
            .buttonStyle(SonosRowStyle(isOpen: false, cornerRadius: 20, focusScale: 1.012))
            .focused($focus, equals: .format)
            .accessibilityIdentifier("sonos-format-label")
            Button { Task { await model.restoreNow() } } label: {
                SonosRowLabel(name: Text("Restore speaker now"), symbol: "arrow.uturn.backward", isQuiet: true)
            }
            .buttonStyle(SonosRowStyle(isOpen: false, cornerRadius: 20, focusScale: 1.012))
            .focused($focus, equals: .restore)
            .accessibilityIdentifier("sonos-restore")
            Button(action: onFind) {
                SonosRowLabel(name: Text("Find my Sonos"), symbol: "magnifyingglass", isQuiet: true)
            }
            .buttonStyle(SonosRowStyle(isOpen: false, cornerRadius: 20, focusScale: 1.012))
            .focused($focus, equals: .find)
            .accessibilityIdentifier("sonos-find")
            Button(role: .destructive, action: onRemoveRoom) {
                SonosRowLabel(name: Text("Remove Sonos"), symbol: "minus.circle", isQuiet: true)
            }
            .buttonStyle(SonosRowStyle(isOpen: false, cornerRadius: 20, focusScale: 1.012))
            .focused($focus, equals: .removeRoom)
            .accessibilityIdentifier("sonos-remove")
        }
    }

    static func formatModeText(_ mode: SonosFormatLabelMode) -> Text {
        switch mode {
        case .whenItChanges: Text("When it changes")
        case .always: Text("Always")
        case .never: Text("Never")
        }
    }

    static func splitFormat(_ format: String) -> (main: String, detail: String?) {
        guard let open = format.firstIndex(of: "("), format.hasSuffix(")") else { return (format, nil) }
        return (String(format[..<open]).trimmingCharacters(in: .whitespaces), String(format[open...]))
    }
}

private struct SonosHeaderLabel: View {
    let symbol: String
    let title: Text
    let subtitle: Text
    let isOn: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = SonosInk(scheme: scheme)
        HStack(spacing: 0) {
            Image(systemName: symbol)
                .font(PlozzTypography.font(size: 27, weight: .regular))
                .foregroundStyle(isFocused ? ink.onPlate : ink.text(0.78))
                .frame(width: 54)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                title.font(PlozzTypography.font(size: 26, weight: .semibold))
                subtitle.font(PlozzTypography.font(size: 19, weight: .regular))
                    .foregroundStyle(isFocused ? ink.onPlateText(0.55) : ink.text(SonosInk.tertiary))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            (isOn ? Text("On") : Text("Off"))
                .font(PlozzTypography.font(size: 26, weight: .medium))
                .foregroundStyle(isFocused ? ink.onPlateText(0.55) : ink.text(0.6))
                .frame(minWidth: 48, alignment: .trailing)
        }
        .foregroundStyle(isFocused ? ink.onPlate : Color.primary)
        .padding(.leading, 12).padding(.trailing, 24)
        .frame(height: 84)
    }
}

private struct SonosRowLabel<ValueContent: View>: View {
    var name: Text
    var symbol: String?
    var art: SonosArtKind?
    var groove: SonosGrooveGeometry?
    var isOpen = false
    var isCompact = false
    var isQuiet = false
    var isReading = false
    var isWideValue = false
    var canDecrease = true
    var canIncrease = true
    var showsChevron = false
    let valueContent: ValueContent

    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var scheme

    init(
        name: Text,
        symbol: String? = nil,
        art: SonosArtKind? = nil,
        groove: SonosGrooveGeometry? = nil,
        isOpen: Bool = false,
        isCompact: Bool = false,
        isQuiet: Bool = false,
        isReading: Bool = false,
        isWideValue: Bool = false,
        canDecrease: Bool = true,
        canIncrease: Bool = true,
        showsChevron: Bool = false,
        @ViewBuilder valueContent: () -> ValueContent
    ) {
        self.name = name
        self.symbol = symbol
        self.art = art
        self.groove = groove
        self.isOpen = isOpen
        self.isCompact = isCompact
        self.isQuiet = isQuiet
        self.isReading = isReading
        self.isWideValue = isWideValue
        self.canDecrease = canDecrease
        self.canIncrease = canIncrease
        self.showsChevron = showsChevron
        self.valueContent = valueContent()
    }

    init(
        name: Text,
        symbol: String? = nil,
        art: SonosArtKind? = nil,
        value: Text? = nil,
        groove: SonosGrooveGeometry? = nil,
        isOpen: Bool = false,
        isCompact: Bool = false,
        isQuiet: Bool = false,
        isReading: Bool = false,
        isWideValue: Bool = false,
        canDecrease: Bool = true,
        canIncrease: Bool = true,
        showsChevron: Bool = false
    ) where ValueContent == Optional<Text> {
        self.init(
            name: name, symbol: symbol, art: art, groove: groove, isOpen: isOpen, isCompact: isCompact,
            isQuiet: isQuiet, isReading: isReading, isWideValue: isWideValue, canDecrease: canDecrease,
            canIncrease: canIncrease, showsChevron: showsChevron
        ) {
            value
        }
    }

    var body: some View {
        let ink = SonosInk(scheme: scheme)
        let onPlate = isFocused && !isOpen
        let showsGroove = (isOpen || isReading) && groove != nil
        HStack(spacing: 0) {
            gutter(ink, onPlate: onPlate)
            name
                .font(PlozzTypography.font(size: isCompact ? 22 : 24, weight: .medium))
                .foregroundStyle(onPlate ? ink.onPlate : (isQuiet ? ink.text(0.62) : ink.text(0.86)))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsGroove, let groove {
                SonosGroove(geometry: groove, isOpen: isOpen && !isReading, isOnPlate: false, compact: isCompact)
                    .padding(.horizontal, isCompact ? 20 : 26)
            }
            valueArea(ink, onPlate: onPlate)
        }
        .padding(.leading, isCompact ? 8 : 12).padding(.trailing, isCompact ? 18 : 24)
        .frame(height: isCompact ? 48 : 56)
    }

    @ViewBuilder private func gutter(_ ink: SonosInk, onPlate: Bool) -> some View {
        ZStack {
            Color.clear
            if let art {
                SonosSpeakerArt(kind: art)
                    .frame(width: art == .sub ? (isCompact ? 28 : 34) : (isCompact ? 36 : 44))
            } else if let symbol {
                Image(systemName: symbol)
                    .font(PlozzTypography.font(size: 27, weight: .regular))
                    .foregroundStyle(onPlate ? ink.onPlate : ink.text(0.78))
            }
        }
        .frame(width: isCompact ? 46 : 54)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func valueArea(_ ink: SonosInk, onPlate: Bool) -> some View {
        let font = PlozzTypography.font(size: isCompact ? 23 : 26, weight: isOpen || isReading ? .semibold : .medium)
        let fixedWidth: CGFloat? = (isOpen || isReading) && !isWideValue ? (isCompact ? 112 : 170) : nil
        HStack(spacing: isCompact ? 6 : 10) {
            if isOpen {
                chevron("chevron.backward", dimmed: !canDecrease, ink: ink)
            }
            valueContent
                .font(font)
                .foregroundStyle(isOpen || isReading ? Color.primary : (onPlate ? ink.onPlateText(0.58) : ink.text(0.6)))
            if isOpen {
                chevron("chevron.forward", dimmed: !canIncrease, ink: ink)
            } else if showsChevron {
                Image(systemName: "chevron.forward")
                    .font(PlozzTypography.font(size: 20, weight: .semibold))
                    .foregroundStyle(onPlate ? ink.onPlateText(0.4) : ink.text(0.36))
                    .accessibilityHidden(true)
            }
        }
        .frame(width: fixedWidth, alignment: .trailing)
    }

    private func chevron(_ name: String, dimmed: Bool, ink: SonosInk) -> some View {
        Image(systemName: name)
            .font(PlozzTypography.font(size: 22, weight: .medium))
            .foregroundStyle(ink.text(0.6))
            .opacity(dimmed ? 0.25 : 1)
            .accessibilityHidden(true)
    }
}

private struct SonosRowStyle: ButtonStyle {
    var isOpen: Bool
    var cornerRadius: CGFloat
    var focusScale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, style: self)
    }

    private struct RowBody: View {
        let configuration: Configuration
        let style: SonosRowStyle
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @Environment(\.sonosReduceMotion) private var carriedReduceMotion

        var body: some View {
            let ink = SonosInk(scheme: scheme)
            let shape = RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
            let reduceMotion = systemReduceMotion || carriedReduceMotion
            configuration.label
                .background {
                    if style.isOpen {
                        shape.fill(ink.text(0.09))
                    } else if isFocused {
                        shape.fill(ink.plate).shadow(color: .black.opacity(0.4), radius: 16, y: 12)
                    } else if configuration.isPressed {
                        shape.fill(ink.text(0.09))
                    }
                }
                .contentShape(shape)
                .scaleEffect(isFocused && !style.isOpen && !reduceMotion ? style.focusScale : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFocused)
        }
    }
}

private struct SonosAddList: View {
    let model: SonosSettingsModel
    let tab: SonosTab
    let onAdd: (SonosSetting) -> Void

    @FocusState private var focus: SonosSetting?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = SonosInk(scheme: scheme)
        let columns = SonosAddColumns.make(offered: model.addable(in: tab))
        VStack(alignment: .leading, spacing: 0) {
            Text("Add to \(Text(tab.title))", comment: "Heading for adding a Sonos setting to the selected profile tab.")
                .font(PlozzTypography.font(size: 17, weight: .semibold))
                .tracking(1)
                .textCase(.uppercase)
                .foregroundStyle(ink.text(SonosInk.tertiary))
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 60) {
                VStack(alignment: .leading, spacing: 0) {
                    group(title: Text(verbatim: model.room?.modelName ?? ""), settings: columns.left, ink: ink)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(columns.right, id: \.group) { entry in
                        group(title: title(entry.group), settings: entry.settings, ink: ink)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            Spacer(minLength: 12)
            HStack {
                Text("Each one starts where the speaker is now")
                Spacer()
                Text("Select adds · Back closes")
            }
            .font(PlozzTypography.font(size: 16, weight: .regular))
            .foregroundStyle(ink.text(SonosInk.tertiary))
        }
        .padding(.horizontal, 34).padding(.top, 20).padding(.bottom, 16)
        .frame(minHeight: 430, alignment: .topLeading)
        .background { SonosGlass(shape: RoundedRectangle(cornerRadius: 30, style: .continuous)) }
        .onAppear {
            DispatchQueue.main.async { focus = columns.ordered.first { model.canAdd($0, in: tab) } }
        }
    }

    @ViewBuilder private func group(title: Text, settings: [SonosSetting], ink: SonosInk) -> some View {
        if !settings.isEmpty {
            title
                .font(PlozzTypography.font(size: 16, weight: .semibold))
                .tracking(1)
                .textCase(.uppercase)
                .foregroundStyle(ink.text(SonosInk.tertiary))
                .padding(.top, 12).padding(.bottom, 5)
                .accessibilityAddTraits(.isHeader)
            ForEach(settings, id: \.self) { setting in item(setting, ink: ink) }
        }
    }

    @ViewBuilder private func item(_ setting: SonosSetting, ink: SonosInk) -> some View {
        let info = SonosSettingInfo.info(for: setting)
        if model.canAdd(setting, in: tab) {
            Button { onAdd(setting) } label: {
                SonosAddItem(name: Text(info.name), detail: nowText(setting, info))
            }
            .buttonStyle(SonosAddItemStyle())
            .focused($focus, equals: setting)
        } else {
            HStack {
                Text(info.name)
                Spacer()
                Text("not tuned yet")
                    .font(PlozzTypography.font(size: 19, weight: .medium))
                    .foregroundStyle(ink.text(SonosInk.tertiary))
            }
            .font(PlozzTypography.font(size: 22, weight: .medium))
            .foregroundStyle(ink.text(0.4))
            .padding(.horizontal, 14)
            .frame(height: 44)
            .accessibilityElement(children: .combine)
        }
    }

    private func nowText(_ setting: SonosSetting, _ info: SonosSettingInfo) -> Text? {
        guard let value = model.liveValue(for: setting) else { return nil }
        if let word = info.words[value] {
            return Text("now \(Text(word))", comment: "Current live value hint next to an addable Sonos setting.")
        }
        return Text("now \(info.numberText(value) ?? String(value))", comment: "Current live numeric value hint next to an addable Sonos setting.")
    }

    private func title(_ group: SonosSettingInfo.Group) -> Text {
        switch group {
        case .speaker: Text(verbatim: model.room?.modelName ?? "")
        case .sub: Text("Sub")
        case .surrounds: Text("Surrounds")
        case .volume: Text("Volume")
        }
    }
}

private struct SonosAddItem: View {
    let name: Text
    let detail: Text?
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = SonosInk(scheme: scheme)
        HStack {
            name.font(PlozzTypography.font(size: 22, weight: .medium))
            Spacer(minLength: 14)
            detail?.font(PlozzTypography.font(size: 19, weight: .medium))
                .foregroundStyle(isFocused ? ink.onPlateText(0.55) : ink.text(SonosInk.tertiary))
        }
        .foregroundStyle(isFocused ? ink.onPlate : Color.primary)
        .padding(.horizontal, 14)
        .frame(height: 44)
    }
}

private struct SonosAddItemStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AddItemBody(configuration: configuration)
    }

    private struct AddItemBody: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let ink = SonosInk(scheme: scheme)
            configuration.label
                .background {
                    if isFocused {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ink.plate)
                    }
                }
        }
    }
}
#endif
