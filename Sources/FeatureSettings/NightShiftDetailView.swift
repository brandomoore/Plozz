#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

private let circadianRowLabelWidth: CGFloat = 160

struct NightShiftDetailView: View {
    @Bindable var model: NightShiftSettingsModel

    var body: some View {
        SettingsSplitLayout(title: "Circadian Mode", rows: CircadianRowsBuilder(model: model).rows)
            .onChange(of: model.settings.isEnabled) { _, enabled in
                if !enabled { model.isPreviewing = false }
            }
            .onDisappear { model.isPreviewing = false }
    }
}

@MainActor
struct CircadianRowsBuilder {
    let model: NightShiftSettingsModel

    var rows: [SettingsSplitRow] {
        [
            SettingsSplitRow(
                id: "night-shift",
                title: "Circadian Mode",
                description: "Warms and dims the display at night to help you sleep.",
            ) {
                CircadianDetail(model: model)
            }
        ]
    }
}

private struct CircadianDetail: View {
    @Bindable var model: NightShiftSettingsModel
    @Environment(\.locale) private var locale

    var body: some View {
        SettingsControlRows(nonTVSpacing: SettingsMetrics.sectionSpacing) {
            NightShiftScheduleControl(model: model)

            if model.settings.isEnabled {
                if model.settings.scheduleMode != .alwaysOn {
                    SettingsStepper(
                        options: NightShiftSettingsModel.fadeOptions,
                        selection: Binding(
                            get: { clampedFade },
                            set: { model.settings.fadeMinutes = $0 }
                        ),
                        label: "Fade", labelWidth: circadianRowLabelWidth,
                        verbatimTitle: {
                            NightShiftSettingsModel.fadeLabel(minutes: $0, locale: locale)
                        }
                    )
                    .tvOSFocusSection().settingsSearchAnchor("circadian-fade")
                }

                SettingsStepper(
                    options: NightShiftDimness.allCases,
                    selection: $model.settings.dimness,
                    onFocusChange: { model.isPreviewing = $0 },
                    label: "Darkness", labelWidth: circadianRowLabelWidth,
                    title: { $0.displayName }
                )
                .tvOSFocusSection().settingsSearchAnchor("circadian-dimness")

                SettingsStepper(
                    options: NightShiftWarmth.allCases,
                    selection: $model.settings.warmth,
                    onFocusChange: { model.isPreviewing = $0 },
                    label: "Warmth", labelWidth: circadianRowLabelWidth,
                    title: { $0.displayName }
                )
                .tvOSFocusSection().settingsSearchAnchor("circadian-warmth")

                LabeledSettingRow("Preview", labelWidth: circadianRowLabelWidth) {
                    HStack(spacing: 28) {
                        DayNightDial(
                            intensity: model.currentIntensity,
                            progress: model.previewProgress
                        )
                        .frame(width: 160, height: 84)
                        previewButton
                        Spacer(minLength: 0)
                    }
                }
                .tvOSFocusSection()
            }
        }
        .onDisappear { model.isPreviewing = false }
    }

    private var previewButton: some View {
        Button {
            model.runDayNightPreview()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "moon.stars.fill")
                Text(model.previewProgress == nil ? "Preview a day" : model.previewClockText)
                    .monospacedDigit()
            }
            .font(SettingsRowMetrics.titleFont)
            .padding(.horizontal, 4)
        }
        .buttonStyle(PlozzSeasonTabStyle(isSelected: false))
    }

    private var clampedFade: Int {
        NightShiftSettingsModel.fadeOptions.min(by: {
            abs($0 - model.settings.fadeMinutes) < abs($1 - model.settings.fadeMinutes)
        }) ?? 90
    }
}

// MARK: - Unified schedule control

private struct NightShiftScheduleControl: View {
    @Bindable var model: NightShiftSettingsModel
    @Environment(\.locale) private var locale

    @State private var focusedMode: NightShiftMode?

    private var describedMode: NightShiftMode { focusedMode ?? mode }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsSegmentedPicker(
                options: NightShiftMode.allCases,
                selection: modeBinding,
                title: { $0.title },
                onFocusedOptionChange: { focusedMode = $0 }
            )
            .tvOSFocusSection()
            .settingsSearchAnchor(
                "circadian-mode-tv",
                fallbackFor: ["circadian"] + SettingsSearchCatalog.circadianScheduleFallbacks(
                    isEnabled: model.settings.isEnabled, mode: model.settings.scheduleMode
                )
            )

            Text(describedMode.detail)
                .settingsHelperText()
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .frame(maxWidth: .infinity, alignment: .leading)

            modeExtras
                .padding(.top, 40)
        }
        .animation(.easeInOut(duration: 0.18), value: describedMode)
        .animation(.easeInOut(duration: 0.18), value: mode)
    }

    @ViewBuilder
    private var modeExtras: some View {
        switch mode {
        case .off, .alwaysOn:
            EmptyView()
        case .auto:
            locationMenu
                .tvOSFocusSection()
        case .manual:
            SettingsControlRows(nonTVSpacing: 20) {
                timeStepper("Turns on", minutes: model.settings.manualOnMinutes) {
                    model.settings.manualOnMinutes = $0
                }
                .tvOSFocusSection().settingsSearchAnchor("circadian-on")
                timeStepper("Turns off", minutes: model.settings.manualOffMinutes) {
                    model.settings.manualOffMinutes = $0
                }
                .tvOSFocusSection().settingsSearchAnchor("circadian-off")
            }
        }
    }

    // MARK: Mode binding

    private var mode: NightShiftMode {
        guard model.settings.isEnabled else { return .off }
        switch model.settings.scheduleMode {
        case .solar: return .auto
        case .manual: return .manual
        case .alwaysOn: return .alwaysOn
        }
    }

    private var modeBinding: Binding<NightShiftMode> {
        Binding(
            get: { mode },
            set: { newMode in
                switch newMode {
                case .off:
                    model.settings.isEnabled = false
                case .auto:
                    model.settings.isEnabled = true
                    model.settings.scheduleMode = .solar
                case .manual:
                    model.settings.isEnabled = true
                    model.settings.scheduleMode = .manual
                case .alwaysOn:
                    model.settings.isEnabled = true
                    model.settings.scheduleMode = .alwaysOn
                }
            }
        )
    }

    // MARK: Extras

    private var locationMenu: some View {
        SettingsMenuRow(title: "Location", value: Text(model.region.name)) {
            Picker("Location", selection: $model.settings.regionID) {
                ForEach(NightShiftRegion.sortedCatalog) { region in
                    Text(region.name).tag(region.id)
                }
            }
            .pickerStyle(.inline)
        }
        .settingsSearchAnchor("circadian-region")
    }

    private func timeStepper(
        _ label: LocalizedStringResource,
        minutes: Int,
        commit: @escaping (Int) -> Void
    ) -> some View {
        SettingsStepper(
            options: NightShiftSettingsModel.manualClockOptions,
            selection: Binding(
                get: { NightShiftSettingsModel.nearestManualClockOption(to: minutes) },
                set: { commit($0) }
            ),
            wraps: true,
            label: label, labelWidth: circadianRowLabelWidth,
            verbatimTitle: {
                model.clockLabel(minutes: $0, locale: locale)
            }
        )
    }

}

// MARK: - Unified mode

private enum NightShiftMode: String, CaseIterable, Hashable {
    case off, auto, manual, alwaysOn

    var title: LocalizedStringResource {
        switch self {
        case .off:
            return LocalizedStringResource(
                "circadianMode.off",
                defaultValue: "Off",
                comment: "Circadian (Night Shift) mode option in Settings."
            )
        case .auto:
            return LocalizedStringResource(
                "circadianMode.auto",
                defaultValue: "Auto",
                comment: "Circadian (Night Shift) mode option in Settings."
            )
        case .manual:
            return LocalizedStringResource(
                "circadianMode.manual",
                defaultValue: "Manual",
                comment: "Circadian (Night Shift) mode option in Settings."
            )
        case .alwaysOn:
            return LocalizedStringResource(
                "circadianMode.alwaysOn",
                defaultValue: "Always On",
                comment: "Circadian (Night Shift) mode option in Settings."
            )
        }
    }

    var detail: LocalizedStringResource {
        switch self {
        case .off:
            return LocalizedStringResource(
                "circadianMode.detail.off",
                defaultValue: "The picture is never dimmed or warmed.",
                comment: "One-line explanation shown under the Circadian mode picker."
            )
        case .auto:
            return LocalizedStringResource(
                "circadianMode.detail.auto",
                defaultValue: "Warms automatically from sunset to sunrise for your location.",
                comment: "One-line explanation shown under the Circadian mode picker."
            )
        case .manual:
            return LocalizedStringResource(
                "circadianMode.detail.manual",
                defaultValue: "Warms between two times you set each day.",
                comment: "One-line explanation shown under the Circadian mode picker."
            )
        case .alwaysOn:
            return LocalizedStringResource(
                "circadianMode.detail.alwaysOn",
                defaultValue: "Always warm, at full strength, around the clock.",
                comment: "One-line explanation shown under the Circadian mode picker."
            )
        }
    }
}

// MARK: - Day/night preview dial

private struct DayNightDial: View {
    var intensity: Double
    var progress: Double?

    private static let dayTop = (0.40, 0.68, 0.95)
    private static let dayBottom = (0.72, 0.86, 0.99)
    private static let duskTop = (0.86, 0.46, 0.30)
    private static let duskBottom = (0.99, 0.72, 0.38)
    private static let nightTop = (0.03, 0.05, 0.14)
    private static let nightBottom = (0.10, 0.13, 0.26)

    var body: some View {
        let p = progress ?? 0.5
        let sky = skyColors()
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let bodySize = h * 0.34
            let starSize = max(2.0, h * 0.045)
            let x = w * p
            let y = h * (0.84 - 0.58 * sin(.pi * p))
            let isNight = intensity > 0.5
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(colors: [sky.top, sky.bottom], startPoint: .top, endPoint: .bottom)
                    )

                if intensity > 0.55 {
                    ForEach(Array(Self.stars.enumerated()), id: \.offset) { _, star in
                        Circle()
                            .fill(.white.opacity(0.75))
                            .frame(width: starSize, height: starSize)
                            .position(x: w * star.0, y: h * star.1)
                    }
                }

                Circle()
                    .fill(isNight ? Color(.sRGB, red: 0.92, green: 0.94, blue: 1.0)
                                  : Color(.sRGB, red: 1.0, green: 0.86, blue: 0.34))
                    .frame(width: bodySize, height: bodySize)
                    .shadow(
                        color: (isNight ? Color.white : Color(.sRGB, red: 1.0, green: 0.8, blue: 0.3)).opacity(0.6),
                        radius: 6
                    )
                    .position(x: x, y: y)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .animation(.linear(duration: 0.06), value: progress)
    }

    private static let stars: [(Double, Double)] = [(0.24, 0.30), (0.55, 0.48), (0.79, 0.26)]

    private func skyColors() -> (top: Color, bottom: Color) {
        let i = max(0, min(1, intensity))
        let top: (Double, Double, Double)
        let bottom: (Double, Double, Double)
        if i <= 0.5 {
            let t = i / 0.5
            top = lerp(Self.dayTop, Self.duskTop, t)
            bottom = lerp(Self.dayBottom, Self.duskBottom, t)
        } else {
            let t = (i - 0.5) / 0.5
            top = lerp(Self.duskTop, Self.nightTop, t)
            bottom = lerp(Self.duskBottom, Self.nightBottom, t)
        }
        return (color(top), color(bottom))
    }

    private func color(_ rgb: (Double, Double, Double)) -> Color {
        Color(.sRGB, red: rgb.0, green: rgb.1, blue: rgb.2)
    }

    private func lerp(
        _ a: (Double, Double, Double),
        _ b: (Double, Double, Double),
        _ t: Double
    ) -> (Double, Double, Double) {
        (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
    }
}
#endif
