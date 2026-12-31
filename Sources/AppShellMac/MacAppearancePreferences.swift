#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

extension EnvironmentValues {
    @Entry var macTransparencyPreference: TransparencyPreference = .default
    @Entry var macCardScale: CGFloat = UIDensity.default.scale

    var macReduceTransparency: Bool {
        macTransparencyPreference.reducesTransparency(systemReduceTransparency: accessibilityReduceTransparency)
    }
}

extension View {
    @MainActor
    func macAppearancePreferences(_ viewer: MacViewer?) -> some View {
        environment(\.macTransparencyPreference, viewer?.transparency.preference ?? .default)
            .overlay {
                if let model = viewer?.nightShift {
                    MacCircadianTint(model: model)
                }
            }
    }

    func macCardPresentation(_ style: CardStyle) -> some View {
        padding(style == .framed ? CardGeometry.inset : 0)
            .background {
                if style == .framed { MacCardSurface() }
            }
    }
}

struct MacPromptPrimaryButtonStyle: ButtonStyle {
    @Environment(\.themePalette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MacHeroButtonMetrics.font)
            .foregroundStyle(palette.isLight ? Color.white : Color.black)
            .padding(.horizontal, 18)
            .frame(minHeight: MacHeroButtonMetrics.height)
            .background(palette.accent, in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct MacCardSurface: View {
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.themePalette) private var palette

    var body: some View {
        if opaque {
            CardGeometry.card.fill(palette.opaqueGradientSurface.fill)
                .overlay { CardGeometry.card.strokeBorder(palette.cardBorder) }
        } else if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: CardGeometry.card)
        } else {
            CardGeometry.card.fill(.regularMaterial)
        }
    }
}

private struct MacCircadianTint: View {
    let model: NightShiftSettingsModel

    var body: some View {
        let channels = model.channelScalars
        if channels != .identity {
            Color(.sRGB, red: channels.red, green: channels.green, blue: channels.blue)
                .blendMode(.multiply)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

enum MacAppearanceSearch {
    @MainActor
    static func targets(for viewer: MacViewer) -> [String] {
        let settings = viewer.nightShift.settings
        var base = ["liquid-glass", "card-style", "circadian", "watch-indicators", "episode-count", "display-size"]
        if viewer.watchStatus.indicator != .hidden { base.append("watch-indicator-color") }
        if viewer.watchStatus.showsUnwatchedEpisodeCount { base.append("episode-count-style") }
        guard settings.isEnabled else { return base }
        let hidden = SettingsSearchCatalog.circadianScheduleFallbacks(isEnabled: true, mode: settings.scheduleMode)
        return base + SettingsSearchCatalog.targets(on: .circadian).filter {
            $0 != "circadian" && $0 != "circadian-mode-tv" && !hidden.contains($0)
        }
    }
}

struct MacCircadianSettings: View {
    @Bindable var model: NightShiftSettingsModel

    var body: some View {
        MacSettingsSection(title: "Circadian Mode", systemImage: "sun.and.horizon") {
            Toggle("Enabled", isOn: $model.settings.isEnabled)
                .accessibilityLabel("Circadian Mode")
                .accessibilityIdentifier("circadian")
                .macSetting("circadian")
            if model.settings.isEnabled {
                MacCircadianSchedule(model: model)
                MacCircadianPicture(model: model)
                if model.settings.scheduleMode != .alwaysOn,
                   model.settings.warmth != .none || model.settings.dimness != .none {
                    MacCircadianPreview(model: model)
                        .id(ObjectIdentifier(model))
                }
            }
        }
    }
}

private struct MacCircadianSchedule: View {
    @Bindable var model: NightShiftSettingsModel

    var body: some View {
        Picker("Schedule", selection: $model.settings.scheduleMode) {
            ForEach(NightShiftScheduleMode.allCases) { mode in Text(mode.displayName).tag(mode) }
        }
        .pickerStyle(.segmented)
        .macSetting("circadian-schedule-mobile")

        switch model.settings.scheduleMode {
        case .solar:
            Picker("Location", selection: Binding(
                get: { model.region.id }, set: { model.settings.regionID = $0 }
            )) {
                ForEach(NightShiftRegion.sortedCatalog) { region in Text(verbatim: region.name).tag(region.id) }
            }
            .macSetting("circadian-region")
        case .manual:
            DatePicker("Turns on", selection: $model.settings.macManualOnTime, displayedComponents: .hourAndMinute)
                .environment(\.timeZone, .gmt)
                .macSetting("circadian-on")
            DatePicker("Turns off", selection: $model.settings.macManualOffTime, displayedComponents: .hourAndMinute)
                .environment(\.timeZone, .gmt)
                .macSetting("circadian-off")
        case .alwaysOn:
            EmptyView()
        }
    }
}

extension NightShiftSettings {
    var macManualOnTime: Date {
        get { Date(timeIntervalSinceReferenceDate: Double(manualOnMinutes) * 60) }
        set { manualOnMinutes = Self.clockMinutes(newValue) }
    }

    var macManualOffTime: Date {
        get { Date(timeIntervalSinceReferenceDate: Double(manualOffMinutes) * 60) }
        set { manualOffMinutes = Self.clockMinutes(newValue) }
    }

    private static func clockMinutes(_ date: Date) -> Int {
        let time = Calendar.current.dateComponents(in: .gmt, from: date)
        return (time.hour ?? 0) * 60 + (time.minute ?? 0)
    }
}

private struct MacCircadianPicture: View {
    @Bindable var model: NightShiftSettingsModel
    @Environment(\.locale) private var locale

    var body: some View {
        Picker("Warmth", selection: $model.settings.warmth) {
            ForEach(NightShiftWarmth.allCases) { level in Text(level.displayName).tag(level) }
        }
        .macSetting("circadian-warmth")
        Picker("Dimness", selection: $model.settings.dimness) {
            ForEach(NightShiftDimness.allCases) { level in Text(level.displayName).tag(level) }
        }
        .macSetting("circadian-dimness")
        if model.settings.scheduleMode != .alwaysOn {
            Picker("Fade", selection: $model.settings.fadeMinutes) {
                ForEach(fadeOptions, id: \.self) { minutes in
                    if minutes == 0 {
                        Text("Off").tag(minutes)
                    } else {
                        Text(NightShiftSettingsModel.fadeLabel(minutes: minutes, locale: locale)).tag(minutes)
                    }
                }
            }
            .macSetting("circadian-fade")
        }
    }

    private var fadeOptions: [Int] {
        Set(NightShiftSettingsModel.fadeOptions + [0, model.settings.fadeMinutes]).sorted()
    }
}

private struct MacCircadianPreview: View {
    @Bindable var model: NightShiftSettingsModel
    @Environment(\.locale) private var locale
    @State private var playing = false

    var body: some View {
        Toggle("Preview at Full Strength", isOn: $model.isPreviewing)
            .disabled(playing)
        Button {
            model.isPreviewing = false
            playing.toggle()
        } label: {
            if playing {
                Label("Stop Preview", systemImage: "stop.fill")
            } else {
                Label("Preview a Day", systemImage: "sun.and.horizon")
            }
        }
        .task(id: playing) {
            guard playing else { return }
            await previewDay()
        }
        .onDisappear {
            playing = false
            model.isPreviewing = false
        }
        if let progress = model.previewProgress {
            ProgressView(value: progress) {
                Text("Simulated time")
            } currentValueLabel: {
                Text(verbatim: model.previewClockText).monospacedDigit()
            }
        } else if !model.isPreviewing {
            Text(model.scheduleSummary(locale: locale)).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func previewDay() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = model.activeTimeZone
        defer {
            model.previewDate = nil
            model.previewProgress = nil
            playing = false
        }
        guard let day = calendar.dateInterval(of: .day, for: .now) else { return }
        let start = ContinuousClock.now
        let steps = 180
        let duration = Duration.seconds(9)
        for step in 0 ..< steps {
            guard !Task.isCancelled else { return }
            let progress = Double(step) / Double(steps)
            model.previewDate = day.start.addingTimeInterval(progress * day.duration)
            model.previewProgress = progress
            do {
                try await Task.sleep(until: start + duration * (step + 1) / steps, clock: .continuous)
            } catch {
                return
            }
        }
    }
}
#endif
